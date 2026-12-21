import {supabase} from './supabase';

// All financial mutations go through authenticated Postgres RPCs, never direct client updates.
export async function submitWithdrawal({amount,bankName,accountName,accountNumber,thixIdReference}){
  if(!supabase) throw new Error('Connect Supabase before submitting a real withdrawal.');
  const {data,error}=await supabase.rpc('submit_withdrawal',{
    p_amount:Number(amount),p_bank_name:bankName,p_account_name:accountName,p_account_number:accountNumber,p_thix_id_reference:thixIdReference
  });
  if(error) throw error;
  return data;
}
export async function reviewWithdrawal({requestId,decision,note=''}){
  if(!supabase) throw new Error('Connect Supabase before reviewing real withdrawals.');
  const {error}=await supabase.rpc('review_withdrawal',{
    p_request_id:requestId,p_decision:decision,p_admin_note:note
  });
  if(error) throw error;
}
export async function loadCustomerData(userId){
  if(!supabase) return null;
  const [wallet,transactions,withdrawals,banks,tasks,notifications,profile]=await Promise.all([
    supabase.from('wallets').select('*').eq('user_id',userId).single(),
    supabase.from('transactions').select('*').eq('user_id',userId).order('created_at',{ascending:false}),
    supabase.from('withdrawal_requests').select('*').eq('user_id',userId).order('created_at',{ascending:false}),
    supabase.from('bank_accounts').select('*').eq('user_id',userId).order('created_at',{ascending:false}),
    supabase.from('tasks').select('*').eq('active',true),
    supabase.from('notifications').select('*').eq('user_id',userId).order('created_at',{ascending:false}),
    supabase.from('profiles').select('id,full_name,email,role,phone_number,referral_code,thix_id_active,account_status,active_plan_id,active_plan_name,active_plan_thix_id,active_plan_expires_at,active_plan_withdrawal_limit,active_plan_withdrawals_used').eq('id',userId).single()
  ]);
  for(const r of [wallet,transactions,withdrawals,banks,tasks,notifications,profile]) if(r.error) throw r.error;
  return {wallet:wallet.data,transactions:transactions.data,withdrawals:withdrawals.data,
    banks:banks.data,tasks:tasks.data,notifications:notifications.data,profile:profile.data};
}
export async function loadAdminWithdrawals(){
  if(!supabase) throw new Error('Connect Supabase first.');
  const {data,error}=await supabase.from('withdrawal_requests').select('*').order('created_at',{ascending:false});
  if(error) throw error; return data;
}
export async function saveSiteContent(key,value){
  if(!supabase) throw new Error('Connect Supabase first.');
  const {error}=await supabase.from('site_content').upsert({key,value,updated_at:new Date().toISOString()});
  if(error) throw error;
}
export async function getSiteContent(key){
  if(!supabase) return null;
  const {data,error}=await supabase.from('site_content').select('value').eq('key',key).maybeSingle();
  if(error) throw error; return data?.value??null;
}
