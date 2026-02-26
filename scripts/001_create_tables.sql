-- TailorPal Database Schema
-- Migration 001: Core Tables

-- Profiles table (extends Supabase auth.users)
CREATE TABLE IF NOT EXISTS profiles (
  id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name TEXT NOT NULL,
  email TEXT NOT NULL,
  avatar_url TEXT,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

ALTER TABLE profiles ENABLE ROW LEVEL SECURITY;

CREATE POLICY "profiles_select_own" ON profiles FOR SELECT USING (auth.uid() = id);
CREATE POLICY "profiles_insert_own" ON profiles FOR INSERT WITH CHECK (auth.uid() = id);
CREATE POLICY "profiles_update_own" ON profiles FOR UPDATE USING (auth.uid() = id);

-- Auto-create profile on signup
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.profiles (id, full_name, email)
  VALUES (
    new.id,
    COALESCE(new.raw_user_meta_data ->> 'full_name', ''),
    COALESCE(new.email, '')
  )
  ON CONFLICT (id) DO NOTHING;
  RETURN new;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION public.handle_new_user();

-- Shops table
CREATE TABLE IF NOT EXISTS shops (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL,
  owner_id UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  phone TEXT,
  address TEXT,
  logo_url TEXT,
  description TEXT,
  is_featured BOOLEAN DEFAULT FALSE,
  is_public BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

ALTER TABLE shops ENABLE ROW LEVEL SECURITY;

-- Shop members (multi-tenant access)
CREATE TABLE IF NOT EXISTS shop_members (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  shop_id UUID NOT NULL REFERENCES shops(id) ON DELETE CASCADE,
  user_id UUID REFERENCES profiles(id) ON DELETE CASCADE,
  email TEXT NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('owner', 'admin', 'staff')),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'active', 'inactive')),
  invited_at TIMESTAMPTZ DEFAULT NOW(),
  joined_at TIMESTAMPTZ,
  UNIQUE(shop_id, email)
);

ALTER TABLE shop_members ENABLE ROW LEVEL SECURITY;

-- Customers table
CREATE TABLE IF NOT EXISTS customers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  shop_id UUID NOT NULL REFERENCES shops(id) ON DELETE CASCADE,
  full_name TEXT NOT NULL,
  phone TEXT NOT NULL,
  address TEXT,
  gender TEXT NOT NULL CHECK (gender IN ('male', 'female')),
  measurements JSONB DEFAULT '{}',
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

ALTER TABLE customers ENABLE ROW LEVEL SECURITY;

-- Orders table
CREATE TABLE IF NOT EXISTS orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  shop_id UUID NOT NULL REFERENCES shops(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES customers(id) ON DELETE CASCADE,
  garment_type TEXT NOT NULL,
  style_description TEXT,
  style_image_url TEXT,
  measurements JSONB DEFAULT '{}',
  custom_measurements JSONB DEFAULT '{}',
  due_date DATE NOT NULL,
  price NUMERIC(12,2) NOT NULL DEFAULT 0,
  amount_paid NUMERIC(12,2) NOT NULL DEFAULT 0,
  balance NUMERIC(12,2) GENERATED ALWAYS AS (price - amount_paid) STORED,
  notes TEXT,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'in-progress', 'completed', 'delivered')),
  created_by UUID REFERENCES profiles(id),
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

ALTER TABLE orders ENABLE ROW LEVEL SECURITY;

-- Order materials
CREATE TABLE IF NOT EXISTS order_materials (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id UUID NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  quantity NUMERIC(10,2) DEFAULT 1,
  unit TEXT DEFAULT 'yards',
  unit_cost NUMERIC(12,2) DEFAULT 0,
  total_cost NUMERIC(12,2) GENERATED ALWAYS AS (quantity * unit_cost) STORED,
  notes TEXT,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

ALTER TABLE order_materials ENABLE ROW LEVEL SECURITY;

-- Expenses
CREATE TABLE IF NOT EXISTS expenses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  shop_id UUID NOT NULL REFERENCES shops(id) ON DELETE CASCADE,
  item_name TEXT NOT NULL,
  category TEXT NOT NULL,
  amount NUMERIC(12,2) NOT NULL,
  date DATE NOT NULL,
  notes TEXT,
  created_by UUID REFERENCES profiles(id),
  created_at TIMESTAMPTZ DEFAULT NOW()
);

ALTER TABLE expenses ENABLE ROW LEVEL SECURITY;

-- Helper function: check if user is member of a shop
CREATE OR REPLACE FUNCTION is_shop_member(shop UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
AS $$
  SELECT EXISTS (
    SELECT 1 FROM shop_members
    WHERE shop_id = shop
    AND user_id = auth.uid()
    AND status = 'active'
  );
$$;

-- Helper function: check if user is shop owner
CREATE OR REPLACE FUNCTION is_shop_owner(shop UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
AS $$
  SELECT EXISTS (
    SELECT 1 FROM shop_members
    WHERE shop_id = shop
    AND user_id = auth.uid()
    AND role = 'owner'
    AND status = 'active'
  );
$$;

-- RLS Policies for shops
CREATE POLICY "shops_select_member" ON shops FOR SELECT USING (is_shop_member(id) OR is_public = TRUE);
CREATE POLICY "shops_insert_authenticated" ON shops FOR INSERT WITH CHECK (auth.uid() = owner_id);
CREATE POLICY "shops_update_owner" ON shops FOR UPDATE USING (is_shop_owner(id));
CREATE POLICY "shops_delete_owner" ON shops FOR DELETE USING (is_shop_owner(id));

-- RLS Policies for shop_members
CREATE POLICY "shop_members_select" ON shop_members FOR SELECT USING (is_shop_member(shop_id) OR user_id = auth.uid() OR email = (SELECT email FROM auth.users WHERE id = auth.uid()));
CREATE POLICY "shop_members_insert_owner" ON shop_members FOR INSERT WITH CHECK (is_shop_owner(shop_id) OR NOT EXISTS (SELECT 1 FROM shop_members WHERE shop_id = shop_members.shop_id));
CREATE POLICY "shop_members_update_owner" ON shop_members FOR UPDATE USING (is_shop_owner(shop_id) OR user_id = auth.uid());
CREATE POLICY "shop_members_delete_owner" ON shop_members FOR DELETE USING (is_shop_owner(shop_id));

-- RLS Policies for customers
CREATE POLICY "customers_select_member" ON customers FOR SELECT USING (is_shop_member(shop_id));
CREATE POLICY "customers_insert_member" ON customers FOR INSERT WITH CHECK (is_shop_member(shop_id));
CREATE POLICY "customers_update_member" ON customers FOR UPDATE USING (is_shop_member(shop_id));
CREATE POLICY "customers_delete_member" ON customers FOR DELETE USING (is_shop_member(shop_id));

-- RLS Policies for orders
CREATE POLICY "orders_select_member" ON orders FOR SELECT USING (is_shop_member(shop_id));
CREATE POLICY "orders_insert_member" ON orders FOR INSERT WITH CHECK (is_shop_member(shop_id));
CREATE POLICY "orders_update_member" ON orders FOR UPDATE USING (is_shop_member(shop_id));
CREATE POLICY "orders_delete_member" ON orders FOR DELETE USING (is_shop_member(shop_id));

-- RLS Policies for order_materials
CREATE POLICY "order_materials_select" ON order_materials FOR SELECT USING (
  EXISTS (SELECT 1 FROM orders WHERE orders.id = order_materials.order_id AND is_shop_member(orders.shop_id))
);
CREATE POLICY "order_materials_insert" ON order_materials FOR INSERT WITH CHECK (
  EXISTS (SELECT 1 FROM orders WHERE orders.id = order_materials.order_id AND is_shop_member(orders.shop_id))
);
CREATE POLICY "order_materials_update" ON order_materials FOR UPDATE USING (
  EXISTS (SELECT 1 FROM orders WHERE orders.id = order_materials.order_id AND is_shop_member(orders.shop_id))
);
CREATE POLICY "order_materials_delete" ON order_materials FOR DELETE USING (
  EXISTS (SELECT 1 FROM orders WHERE orders.id = order_materials.order_id AND is_shop_member(orders.shop_id))
);

-- RLS Policies for expenses
CREATE POLICY "expenses_select_member" ON expenses FOR SELECT USING (is_shop_member(shop_id));
CREATE POLICY "expenses_insert_member" ON expenses FOR INSERT WITH CHECK (is_shop_member(shop_id));
CREATE POLICY "expenses_update_member" ON expenses FOR UPDATE USING (is_shop_member(shop_id));
CREATE POLICY "expenses_delete_member" ON expenses FOR DELETE USING (is_shop_member(shop_id));

-- Create storage bucket for style images
INSERT INTO storage.buckets (id, name, public) VALUES ('style-images', 'style-images', true)
ON CONFLICT (id) DO NOTHING;

-- Storage policies
CREATE POLICY "style_images_select" ON storage.objects FOR SELECT USING (bucket_id = 'style-images');
CREATE POLICY "style_images_insert" ON storage.objects FOR INSERT WITH CHECK (bucket_id = 'style-images' AND auth.role() = 'authenticated');
CREATE POLICY "style_images_delete" ON storage.objects FOR DELETE USING (bucket_id = 'style-images' AND auth.role() = 'authenticated');
