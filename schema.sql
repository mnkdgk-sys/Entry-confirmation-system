-- SupabaseのSQL Editorで実行
-- ※ 何度実行しても安全です（既存のテーブル・ポリシーは上書きされません）

-- ── テーブル ──────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS public.profiles (
  id         UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  name       TEXT NOT NULL,
  is_admin   BOOLEAN NOT NULL DEFAULT FALSE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.attendance (
  id        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id   UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  check_in  TIMESTAMPTZ NOT NULL,
  check_out TIMESTAMPTZ,
  date      DATE NOT NULL DEFAULT CURRENT_DATE
);

CREATE TABLE IF NOT EXISTS public.qr_tokens (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  token      TEXT NOT NULL UNIQUE,
  date       DATE NOT NULL DEFAULT CURRENT_DATE,
  expires_at TIMESTAMPTZ NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ── インデックス ──────────────────────────────────────────

CREATE INDEX IF NOT EXISTS idx_att_user_date ON public.attendance(user_id, date);
CREATE INDEX IF NOT EXISTS idx_att_date      ON public.attendance(date);
CREATE INDEX IF NOT EXISTS idx_qr_token      ON public.qr_tokens(token);

-- ── RLS 有効化（冪等） ────────────────────────────────────

ALTER TABLE public.profiles  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendance ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.qr_tokens  ENABLE ROW LEVEL SECURITY;

-- ── ポリシー（既存を削除してから再作成） ─────────────────

-- profiles
DROP POLICY IF EXISTS "read_all"   ON public.profiles;
DROP POLICY IF EXISTS "insert_own" ON public.profiles;
DROP POLICY IF EXISTS "update_own" ON public.profiles;

CREATE POLICY "read_all"   ON public.profiles FOR SELECT USING (true);
CREATE POLICY "insert_own" ON public.profiles FOR INSERT WITH CHECK (auth.uid() = id);
CREATE POLICY "update_own" ON public.profiles FOR UPDATE USING (auth.uid() = id);

-- attendance
DROP POLICY IF EXISTS "read_all"   ON public.attendance;
DROP POLICY IF EXISTS "insert_own" ON public.attendance;
DROP POLICY IF EXISTS "update"     ON public.attendance;
DROP POLICY IF EXISTS "delete"     ON public.attendance;

CREATE POLICY "read_all"   ON public.attendance FOR SELECT USING (true);
CREATE POLICY "insert_own" ON public.attendance FOR INSERT
  WITH CHECK (auth.uid() = user_id);
CREATE POLICY "update"     ON public.attendance FOR UPDATE USING (
  auth.uid() = user_id OR
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin)
);
CREATE POLICY "delete"     ON public.attendance FOR DELETE USING (
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin)
);

-- qr_tokens
DROP POLICY IF EXISTS "read_all"    ON public.qr_tokens;
DROP POLICY IF EXISTS "admin_write" ON public.qr_tokens;

CREATE POLICY "read_all"    ON public.qr_tokens FOR SELECT USING (true);
CREATE POLICY "admin_write" ON public.qr_tokens FOR ALL USING (
  EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin)
);

-- ── トリガー（サインアップ時にprofileを自動作成） ─────────

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER SECURITY DEFINER LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO public.profiles(id, name)
  VALUES (
    NEW.id,
    COALESCE(NEW.raw_user_meta_data->>'name', split_part(NEW.email,'@',1))
  )
  ON CONFLICT (id) DO NOTHING;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

-- ── 既存ユーザーのprofile補完 ─────────────────────────────
-- サインアップ済みでprofileが無いユーザーを補完します
-- ※ STEP 9 の管理者設定は Supabase ダッシュボードで行ってください（schema.sql には書かない）

INSERT INTO public.profiles (id, name, is_admin)
SELECT
  id,
  COALESCE(raw_user_meta_data->>'name', split_part(email,'@',1)),
  false
FROM auth.users
ON CONFLICT (id) DO NOTHING;
