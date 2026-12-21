-- THIX PAY support centre settings
-- Run once in Supabase SQL Editor.

create table if not exists public.thix_support_settings (
  id integer primary key default 1 check (id = 1),
  support_email text not null default '',
  telegram_url text not null default '',
  whatsapp_url text not null default '',
  security_notice text not null default 'Never share your password or one-time code with anyone claiming to be THIX PAY support.',
  updated_at timestamptz not null default now()
);

insert into public.thix_support_settings (id)
values (1)
on conflict (id) do nothing;

alter table public.thix_support_settings enable row level security;

drop policy if exists "Support settings readable by signed in users" on public.thix_support_settings;
create policy "Support settings readable by signed in users"
  on public.thix_support_settings
  for select to authenticated
  using (true);

drop policy if exists "Admins manage support settings" on public.thix_support_settings;
create policy "Admins manage support settings"
  on public.thix_support_settings
  for all to authenticated
  using (public.is_admin())
  with check (public.is_admin());
