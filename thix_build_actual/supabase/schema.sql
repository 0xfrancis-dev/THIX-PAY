-- THIX PAY initial Supabase schema.
-- Apply in Supabase SQL Editor. Review policies before production.
create extension if not exists pgcrypto;
create type public.withdrawal_status as enum ('pending','approved','rejected');
create table if not exists public.profiles(
 id uuid primary key references auth.users(id) on delete cascade,
 full_name text not null default '', email text, role text not null default 'customer' check(role in ('customer','admin')),
 created_at timestamptz not null default now()
);
create table if not exists public.wallets(
 user_id uuid primary key references public.profiles(id) on delete cascade,
 available numeric(14,2) not null default 0 check(available>=0),
 pending numeric(14,2) not null default 0 check(pending>=0),
 updated_at timestamptz not null default now()
);
create table if not exists public.bank_accounts(
 id uuid primary key default gen_random_uuid(), user_id uuid not null references public.profiles(id) on delete cascade,
 bank_name text not null, account_name text not null, account_number_last4 text not null,
 created_at timestamptz not null default now()
);
create table if not exists public.withdrawal_requests(
 id uuid primary key default gen_random_uuid(), user_id uuid not null references public.profiles(id),
 amount numeric(14,2) not null check(amount>=1000), bank_name text not null,
 account_name text not null, account_number_last4 text not null,
 status public.withdrawal_status not null default 'pending', admin_note text,
 reviewed_by uuid references public.profiles(id), reviewed_at timestamptz,
 created_at timestamptz not null default now()
);
create table if not exists public.transactions(
 id uuid primary key default gen_random_uuid(), user_id uuid not null references public.profiles(id),
 reference text unique not null, kind text not null, description text not null,
 amount numeric(14,2) not null, status text not null default 'pending',
 created_at timestamptz not null default now()
);
create table if not exists public.tasks(
 id uuid primary key default gen_random_uuid(), title text not null, description text not null default '',
 reward numeric(14,2) not null default 0, active boolean not null default true,
 created_at timestamptz not null default now()
);
create table if not exists public.task_submissions(
 id uuid primary key default gen_random_uuid(), task_id uuid references public.tasks(id),
 user_id uuid references public.profiles(id), status text not null default 'pending',
 created_at timestamptz not null default now(), unique(task_id,user_id)
);
create table if not exists public.site_content(
 key text primary key, value jsonb not null default '{}'::jsonb, updated_at timestamptz not null default now()
);
create table if not exists public.notifications(
 id uuid primary key default gen_random_uuid(), user_id uuid references public.profiles(id),
 title text not null, body text not null, read_at timestamptz, created_at timestamptz not null default now()
);
create table if not exists public.audit_logs(
 id uuid primary key default gen_random_uuid(), actor_id uuid references public.profiles(id),
 action text not null, target_type text, target_id text, details jsonb not null default '{}',
 created_at timestamptz not null default now()
);
create or replace function public.is_admin() returns boolean language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.profiles where id=auth.uid() and role='admin');
$$;
alter table public.profiles enable row level security;
alter table public.wallets enable row level security;
alter table public.bank_accounts enable row level security;
alter table public.withdrawal_requests enable row level security;
alter table public.transactions enable row level security;
alter table public.tasks enable row level security;
alter table public.task_submissions enable row level security;
alter table public.site_content enable row level security;
alter table public.notifications enable row level security;
alter table public.audit_logs enable row level security;
create policy "profile owner or admin read" on public.profiles for select using(id=auth.uid() or public.is_admin());
create policy "profile owner update limited by app" on public.profiles for update using(id=auth.uid() or public.is_admin());
create policy "wallet owner or admin read" on public.wallets for select using(user_id=auth.uid() or public.is_admin());
create policy "bank owner all" on public.bank_accounts for all using(user_id=auth.uid() or public.is_admin()) with check(user_id=auth.uid() or public.is_admin());
create policy "withdraw owner read" on public.withdrawal_requests for select using(user_id=auth.uid() or public.is_admin());
create policy "withdraw owner create pending" on public.withdrawal_requests for insert with check(user_id=auth.uid() and status='pending');
create policy "withdraw admin update" on public.withdrawal_requests for update using(public.is_admin()) with check(public.is_admin());
create policy "transactions owner or admin read" on public.transactions for select using(user_id=auth.uid() or public.is_admin());
create policy "tasks public read" on public.tasks for select using(active or public.is_admin());
create policy "submission owner read create" on public.task_submissions for select using(user_id=auth.uid() or public.is_admin());
create policy "submission owner insert" on public.task_submissions for insert with check(user_id=auth.uid());
create policy "site content public read" on public.site_content for select using(true);
create policy "site content admin manage" on public.site_content for all using(public.is_admin()) with check(public.is_admin());
create policy "notifications owner or admin" on public.notifications for select using(user_id=auth.uid() or public.is_admin());
create policy "notifications owner update" on public.notifications for update using(user_id=auth.uid() or public.is_admin());
create policy "audit admin only" on public.audit_logs for select using(public.is_admin());
-- IMPORTANT: do NOT update wallets or approve withdrawals directly from the browser.
-- Implement an Edge Function / trusted server transaction with row locks, status check,
-- wallet ledger entry, audit log and notification in one database transaction.
-- Promote the first admin manually using SQL after creating their auth account:
-- update public.profiles set role='admin' where email='YOUR_ADMIN_EMAIL';


-- Signup profile + wallet provisioning. The role is always customer by default.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path=public as $$
begin
  insert into public.profiles(id, full_name, email, role)
  values(new.id, coalesce(new.raw_user_meta_data->>'full_name',''), new.email, 'customer')
  on conflict(id) do nothing;
  insert into public.wallets(user_id, available, pending)
  values(new.id, 0, 0) on conflict(user_id) do nothing;
  return new;
end;
$$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute procedure public.handle_new_user();

-- Atomic request submission: reserves the amount immediately, preventing overspending.
create or replace function public.submit_withdrawal(
  p_amount numeric, p_bank_name text, p_account_name text, p_account_number text
) returns uuid
language plpgsql security definer set search_path=public as $$
declare v_id uuid; v_wallet public.wallets%rowtype; v_reference text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_amount is null or p_amount < 1000 then raise exception 'Minimum withdrawal is ₦1,000'; end if;
  if length(trim(coalesce(p_bank_name,'')))=0 or length(trim(coalesce(p_account_name,'')))=0
     or p_account_number !~ '^[0-9]{10}$' then raise exception 'Valid bank details are required'; end if;
  select * into v_wallet from public.wallets where user_id=auth.uid() for update;
  if not found then raise exception 'Wallet not found'; end if;
  if v_wallet.available < p_amount then raise exception 'Insufficient available balance'; end if;
  update public.wallets set available=available-p_amount, pending=pending+p_amount, updated_at=now()
    where user_id=auth.uid();
  insert into public.withdrawal_requests(user_id,amount,bank_name,account_name,account_number_last4)
  values(auth.uid(),p_amount,trim(p_bank_name),trim(p_account_name),right(p_account_number,4))
  returning id into v_id;
  v_reference := 'WD-' || upper(substr(replace(v_id::text,'-',''),1,12));
  insert into public.transactions(user_id,reference,kind,description,amount,status)
  values(auth.uid(),v_reference,'withdrawal','Withdrawal request awaiting manual review',-p_amount,'pending');
  insert into public.notifications(user_id,title,body)
  values(auth.uid(),'Withdrawal submitted','Your withdrawal request is pending administrator review.');
  return v_id;
end;
$$;
revoke all on function public.submit_withdrawal(numeric,text,text,text) from public;
grant execute on function public.submit_withdrawal(numeric,text,text,text) to authenticated;

-- Call only after the manual bank transfer has actually been made for approval.
-- Rejection returns the reserved funds. The row lock and pending check prevent double review.
create or replace function public.review_withdrawal(
  p_request_id uuid, p_decision text, p_admin_note text default ''
) returns void
language plpgsql security definer set search_path=public as $$
declare v_req public.withdrawal_requests%rowtype; v_reference text;
begin
  if auth.uid() is null or not public.is_admin() then raise exception 'Administrator access required'; end if;
  if p_decision not in ('approved','rejected') then raise exception 'Decision must be approved or rejected'; end if;
  select * into v_req from public.withdrawal_requests where id=p_request_id for update;
  if not found then raise exception 'Withdrawal request not found'; end if;
  if v_req.status <> 'pending' then raise exception 'This request has already been reviewed'; end if;
  if p_decision='rejected' then
    update public.wallets set available=available+v_req.amount,
      pending=greatest(0,pending-v_req.amount),updated_at=now() where user_id=v_req.user_id;
  else
    update public.wallets set pending=greatest(0,pending-v_req.amount),updated_at=now()
      where user_id=v_req.user_id;
  end if;
  update public.withdrawal_requests set status=p_decision::public.withdrawal_status,
    admin_note=left(coalesce(p_admin_note,''),1000),reviewed_by=auth.uid(),reviewed_at=now()
    where id=p_request_id;
  v_reference := 'WD-' || upper(substr(replace(p_request_id::text,'-',''),1,12));
  update public.transactions set status=p_decision,
    description=case when p_decision='approved' then 'Withdrawal manually paid and approved by administrator'
                     else 'Withdrawal rejected; reserved amount returned to wallet' end
    where reference=v_reference;
  insert into public.notifications(user_id,title,body)
  values(v_req.user_id,
    case when p_decision='approved' then 'Withdrawal approved' else 'Withdrawal rejected' end,
    case when p_decision='approved' then 'Your withdrawal was approved. Contact support if you need the transfer reference.'
         else 'Your withdrawal was rejected. The reserved amount has been returned to your available balance.' end);
  insert into public.audit_logs(actor_id,action,target_type,target_id,details)
  values(auth.uid(),'withdrawal_'||p_decision,'withdrawal',p_request_id::text,
    jsonb_build_object('amount',v_req.amount,'user_id',v_req.user_id,'note',left(coalesce(p_admin_note,''),1000)));
end;
$$;
revoke all on function public.review_withdrawal(uuid,text,text) from public;
grant execute on function public.review_withdrawal(uuid,text,text) to authenticated;

-- Admin-only task management. Public users can only read active tasks.
create policy "task admin manage" on public.tasks for all using(public.is_admin()) with check(public.is_admin());
create policy "submission admin update" on public.task_submissions for update using(public.is_admin()) with check(public.is_admin());
create policy "audit admin insert" on public.audit_logs for insert with check(public.is_admin());

-- Storage bucket for public marketing assets; keep private customer documents in a separate
-- private bucket with per-user policies if/when identity verification is introduced.
insert into storage.buckets(id,name,public)
values('thix-public-assets','thix-public-assets',true)
on conflict(id) do nothing;
create policy "public can view thix public assets" on storage.objects
for select using(bucket_id='thix-public-assets');
create policy "admins upload thix public assets" on storage.objects
for insert with check(bucket_id='thix-public-assets' and public.is_admin());
create policy "admins update thix public assets" on storage.objects
for update using(bucket_id='thix-public-assets' and public.is_admin())
with check(bucket_id='thix-public-assets' and public.is_admin());
create policy "admins delete thix public assets" on storage.objects
for delete using(bucket_id='thix-public-assets' and public.is_admin());
