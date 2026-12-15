-- Applied to production 2026-12-14 (migration name: rx_training_opt_in).
-- Rounds Rx is opt-in: today's practice cases join Training Ground's Today
-- only after the player taps "Train this habit". Null = not training.
-- Both apps read profiles.rx_training_since and write it only through
-- set_rx_training(), as set_cohort_reporting() does for cohort_reporting.
alter table public.profiles add column if not exists rx_training_since timestamptz;

comment on column public.profiles.rx_training_since is
  'When the player opted in to daily Rounds Rx practice (null = off). Set only via set_rx_training().';

create or replace function public.set_rx_training(p_on boolean)
returns timestamptz
language sql
security definer
set search_path to 'public'
as $function$
  update public.profiles
     set rx_training_since = case when coalesce(p_on, false)
                                  then coalesce(rx_training_since, now())
                                  else null end
   where id = auth.uid()
  returning rx_training_since;
$function$;

revoke all on function public.set_rx_training(boolean) from public, anon;
grant execute on function public.set_rx_training(boolean) to authenticated, service_role;
