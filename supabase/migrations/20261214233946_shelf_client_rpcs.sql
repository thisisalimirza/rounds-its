-- APPLIED to production (gvbycponexvxsbrlaejw) on 2026-12-14 with the owner's OK,
-- as migration 20261214233946 shelf_client_rpcs.
--
-- Shelf Prep and Step 1 Prep for the iPhone app.
--
-- Why: on the web, Shelf Prep runs in Next.js server actions. They read
-- shelf_questions with the service role (the table has no client access, so
-- answer keys stay on the server) and save through shelf_block_mutate, which
-- only the service role may call. The phone has neither, so it cannot read a
-- question or save an answer today. PLATFORM_CONTRACT.md rule 1: when the web
-- uses the service role, add a security-definer function both apps can call
-- instead of opening the tables.
--
-- These five functions are the web's server actions, line for line, for the
-- signed-in caller (auth.uid()). Every write still goes through
-- shelf_block_mutate, so a block started on one app resumes on the other.
--
--   shelf_bank(exam)                  ids and labels of published items (no
--                                     stems, choices or keys) + "locked"
--   shelf_create_block(...)           createBlock / createStep1Block: the free
--                                     plan check, then insert the block and
--                                     its rows. The phone sends the block id
--                                     (idempotent retry) and the picked items.
--   shelf_block_load(block)           the [blockId] page: block, items with
--                                     the same reveal rule, answers, and the
--                                     "% chose this" figures once completed
--   shelf_save_item(...)              saveItem (tutor reveal included)
--   shelf_block_finish(block, action) suspendBlock / endBlock
--
-- Nothing existing changes. The web keeps working as it does.
--
-- Free plan, as on the web (lib/pro/gate.ts shouldGateFeature):
--   gated = app_config.paywall_enabled is true AND profile_has_pro(uid) is false
--   Shelf: one block per clerkship, up to 10 items.
--   Step 1: one block per discipline ('' = mixed), up to 10 items.
-- When app_config.paywall_enabled is not a boolean the web falls back to its
-- NEXT_PUBLIC_WEB_PAYWALL_ENABLED env flag; SQL can't see that, so it falls
-- back to "off" (open), the generous side. Today the row is true.
--
-- Rollback:
--   drop function if exists public.shelf_bank(text);
--   drop function if exists public.shelf_create_block(uuid, text, text, jsonb, text, text, uuid[]);
--   drop function if exists public.shelf_block_load(uuid);
--   drop function if exists public.shelf_save_item(uuid, jsonb, integer, integer, boolean);
--   drop function if exists public.shelf_block_finish(uuid, text, integer, integer);
--   drop function if exists public.shelf_gated(uuid);

-- ---------------------------------------------------------------------------
-- Helper: the web's shouldGateFeature for one user. Not callable by clients.
-- ---------------------------------------------------------------------------
create or replace function public.shelf_gated(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(
           (select case when jsonb_typeof(value) = 'boolean' then (value)::text::boolean end
              from public.app_config where key = 'paywall_enabled'),
           false)
     and not public.profile_has_pro(p_user_id);
$$;
revoke all on function public.shelf_gated(uuid) from public;
do $acl$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then execute 'revoke all on function public.shelf_gated(uuid) from anon'; end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then execute 'revoke all on function public.shelf_gated(uuid) from authenticated'; end if;
end $acl$;

-- ---------------------------------------------------------------------------
-- shelf_bank: what the landing pages and block assembly need. No content.
-- ---------------------------------------------------------------------------
create or replace function public.shelf_bank(p_exam text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  uid uuid := auth.uid();
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'error', 'Sign in first.');
  end if;
  return jsonb_build_object(
    'ok', true,
    'locked', public.shelf_gated(uid),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', q.id, 'qid', q.qid, 'clerkship', q.clerkship, 'topic', q.topic,
               'discipline', q.discipline, 'system', q.system) order by q.qid)
        from public.shelf_questions q
       where q.status = 'published'
         and q.exam = case when p_exam = 'step1' then 'step1' else 'shelf' end
    ), '[]'::jsonb));
end
$$;

-- ---------------------------------------------------------------------------
-- shelf_create_block: createBlock (Shelf) and createStep1Block (Step 1).
--
-- The phone picks the items with the web's own rules (spreadAcrossTopics,
-- pickDrill, the Step 1 shuffle, and the unused/incorrect/marked filters over
-- the caller's own shelf_answers) from shelf_bank. This function keeps the
-- rules that protect the bank and the plan: only published items of the
-- right exam/clerkship/scope, no repeats, at most 40, the free-plan check and
-- 10-item cap, the drills opt-in, and the timed-mode clock (90 s per item).
-- p_block_id is generated on the phone; sending it twice returns the block
-- the first call made.
-- ---------------------------------------------------------------------------
create or replace function public.shelf_create_block(
  p_block_id uuid,
  p_exam text,
  p_clerkship text,
  p_scope jsonb,
  p_mode text,
  p_kind text,
  p_question_ids uuid[]
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  uid uuid := auth.uid();
  v_exam text := case when p_exam = 'step1' then 'step1' else 'shelf' end;
  v_mode text := case when p_mode = 'tutor' then 'tutor' else 'timed' end;
  v_kind text := 'standard';
  v_ck text;
  v_disc text := '';
  v_sys text := '';
  v_label text;
  v_owner uuid;
  ids uuid[];
  n integer;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'error', 'Sign in to start a block.');
  end if;
  if p_block_id is null then
    return jsonb_build_object('ok', false, 'error', 'Could not start the block. Try again.');
  end if;

  -- One create at a time per player, so two taps can't both use the free block.
  perform pg_advisory_xact_lock(hashtextextended('shelf_create_block:' || uid::text, 0));

  select user_id into v_owner from public.shelf_blocks where id = p_block_id;
  if found then
    if v_owner = uid then
      return jsonb_build_object('ok', true, 'id', p_block_id, 'repeat', true);
    end if;
    return jsonb_build_object('ok', false, 'error', 'Could not start the block. Try again.');
  end if;

  if v_exam = 'shelf' then
    v_ck := p_clerkship;
    v_label := case v_ck
      when 'im' then 'Internal Medicine' when 'surgery' then 'Surgery' when 'peds' then 'Pediatrics'
      when 'obgyn' then 'OB/GYN' when 'psych' then 'Psychiatry' when 'neuro' then 'Neurology'
      when 'fm' then 'Family Medicine' when 'em' then 'Emergency Medicine' end;
    if v_label is null then
      return jsonb_build_object('ok', false, 'error', 'Pick a clerkship.');
    end if;
    if p_kind = 'drill' then v_kind := 'drill'; end if;
  else
    v_ck := 'step1';
    v_disc := coalesce(p_scope->>'discipline', '');
    v_sys := coalesce(p_scope->>'system', '');
    v_label := case v_disc
      when '' then 'mixed' when 'micro' then 'Microbiology' when 'pharm' then 'Pharmacology'
      when 'biochem' then 'Biochemistry & Nutrition' when 'path' then 'Pathology'
      when 'phys' then 'Physiology' when 'immuno' then 'Immunology' when 'genetics' then 'Genetics'
      when 'behavioral' then 'Behavioral Sciences' when 'anatomy' then 'Gross Anatomy & Embryology'
      when 'histo' then 'Histology & Cell Biology' end;
    if v_label is null then
      return jsonb_build_object('ok', false, 'error', 'Pick a discipline.');
    end if;
    if v_sys <> '' and v_sys not in ('devel','heme','neuro','msk','cv','resp_renal','gi','repro_endo','multi','biostat','social') then
      return jsonb_build_object('ok', false, 'error', 'Pick a system.');
    end if;
  end if;

  if public.shelf_gated(uid) then
    if (v_exam = 'shelf' and exists (
          select 1 from public.shelf_blocks where user_id = uid and clerkship = v_ck))
       or (v_exam = 'step1' and exists (
          select 1 from public.shelf_blocks
           where user_id = uid and exam = 'step1' and coalesce(scope->>'discipline', '') = v_disc)) then
      return jsonb_build_object('ok', false, 'upgrade', true, 'error',
        case when v_exam = 'shelf'
          then format('Your free %s block is used. Rounds Pro unlocks unlimited blocks.', v_label)
          else format('Your free %s block is used. Rounds Pro unlocks unlimited Step 1 blocks.', v_label) end);
    end if;
    n := 10;
  else
    n := 40;
  end if;

  if v_kind = 'drill' and not coalesce(
       (select drills_enabled from public.shelf_prefs where user_id = uid), false) then
    return jsonb_build_object('ok', false, 'error', 'Turn on weak-spot drills first.');
  end if;

  -- Keep the phone's order; drop repeats and anything not published in scope.
  select array_agg(d.id order by d.ord) into ids
    from (
      select distinct on (o.id) o.id, o.ord
        from unnest(coalesce(p_question_ids, '{}'::uuid[])) with ordinality as o(id, ord)
       order by o.id, o.ord
    ) d
    join public.shelf_questions q on q.id = d.id
   where q.status = 'published' and q.exam = v_exam and q.clerkship = v_ck
     and (v_disc = '' or q.discipline = v_disc)
     and (v_sys = '' or q.system = v_sys);
  ids := ids[1:n];
  if ids is null or cardinality(ids) = 0 then
    return jsonb_build_object('ok', false, 'error', 'No questions available yet.');
  end if;

  insert into public.shelf_blocks (id, user_id, clerkship, exam, scope, mode, kind, question_ids, time_limit_sec)
  values (
    p_block_id, uid, v_ck, v_exam,
    case when v_exam = 'step1' then jsonb_build_object('discipline', v_disc, 'system', v_sys) else '{}'::jsonb end,
    v_mode, v_kind, ids,
    case when v_mode = 'timed' then cardinality(ids) * 90 else 0 end);

  insert into public.shelf_answers (block_id, user_id, question_id, clerkship, exam, topic, discipline, system, position)
  select p_block_id, uid, q.id, q.clerkship, v_exam, q.topic,
         case when v_exam = 'step1' then q.discipline else '' end,
         case when v_exam = 'step1' then q.system else '' end,
         (o.ord - 1)::integer
    from unnest(ids) with ordinality as o(id, ord)
    join public.shelf_questions q on q.id = o.id;

  return jsonb_build_object('ok', true, 'id', p_block_id, 'size', cardinality(ids));
end
$$;

-- ---------------------------------------------------------------------------
-- shelf_block_load: the block page. Same reveal rule as the web:
-- explanations, the key and the objective appear once the block is
-- completed, or in tutor mode once that item was submitted.
-- ---------------------------------------------------------------------------
create or replace function public.shelf_block_load(p_block_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  uid uuid := auth.uid();
  b public.shelf_blocks%rowtype;
  done boolean;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'error', 'Sign in first.');
  end if;
  select * into b from public.shelf_blocks where id = p_block_id and user_id = uid;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Block not found.');
  end if;
  done := b.status = 'completed';

  return jsonb_build_object(
    'ok', true,
    'block', jsonb_build_object(
      'id', b.id, 'exam', b.exam, 'clerkship', b.clerkship, 'scope', b.scope,
      'mode', b.mode, 'kind', b.kind, 'status', b.status,
      'time_limit_sec', b.time_limit_sec, 'elapsed_sec', b.elapsed_sec,
      'current_index', b.current_index, 'correct_count', b.correct_count,
      'created_at', b.created_at, 'completed_at', b.completed_at),
    'answers', coalesce((
      select jsonb_agg(jsonb_build_object(
               'question_id', a.question_id, 'position', a.position, 'selected', a.selected,
               'is_correct', a.is_correct, 'marked', a.marked, 'struck', to_jsonb(a.struck),
               'note', a.note, 'time_sec', a.time_sec) order by a.position)
        from public.shelf_answers a
       where a.block_id = b.id and a.user_id = uid
    ), '[]'::jsonb),
    'questions', coalesce((
      select jsonb_agg(
               jsonb_build_object(
                 'id', q.id, 'qid', q.qid, 'topic', q.topic, 'stem', q.stem,
                 'choices', case when r.reveal then q.choices else (
                   select jsonb_agg(jsonb_build_object('label', c->>'label', 'text', c->>'text') order by k)
                     from jsonb_array_elements(q.choices) with ordinality as e(c, k)) end)
               || case when r.reveal then jsonb_build_object('correct', q.correct, 'objective', q.objective)
                       else '{}'::jsonb end
               order by o.ord)
        from unnest(b.question_ids) with ordinality as o(id, ord)
        join public.shelf_questions q on q.id = o.id
        left join public.shelf_answers a on a.block_id = b.id and a.question_id = q.id
        cross join lateral (select done or (b.mode = 'tutor' and a.is_correct is not null) as reveal) r
    ), '[]'::jsonb),
    'stats', case when done then coalesce((
      select jsonb_object_agg(s.question_id, jsonb_build_object('total', s.total, 'byChoice', s.by_choice))
        from (
          select x.question_id, sum(x.n)::integer as total, jsonb_object_agg(x.selected, x.n) as by_choice
            from (
              select sa.question_id, sa.selected, count(*)::integer as n
                from public.shelf_answers sa
               where sa.question_id = any(b.question_ids) and sa.selected is not null
               group by sa.question_id, sa.selected
            ) x
           group by x.question_id
        ) s
    ), '{}'::jsonb) else '{}'::jsonb end);
end
$$;

-- ---------------------------------------------------------------------------
-- shelf_save_item: saveItem. p_item keys present = fields to change:
--   question_id (required), selected (letter or null), marked, struck, note,
--   time_sec. Timed mode stores is_correct now but never returns it; tutor
--   mode returns the key, explanations and objective once submitted.
-- ---------------------------------------------------------------------------
create or replace function public.shelf_save_item(
  p_block_id uuid,
  p_item jsonb,
  p_index integer,
  p_elapsed integer,
  p_submit boolean default false
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  uid uuid := auth.uid();
  b public.shelf_blocks%rowtype;
  v_qid uuid;
  v_existing_correct boolean;
  v_locked boolean;
  v_sel text;
  v_patch jsonb := '{}'::jsonb;
  v_res jsonb;
  q record;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'error', 'Sign in first.');
  end if;
  select * into b from public.shelf_blocks where id = p_block_id and user_id = uid;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Block not found.');
  end if;
  if b.status = 'completed' then
    return jsonb_build_object('ok', true, 'reveal', null);
  end if;
  begin
    v_qid := (p_item->>'question_id')::uuid;
  exception when others then
    v_qid := null;
  end;
  if v_qid is null or not (v_qid = any(b.question_ids)) then
    return jsonb_build_object('ok', false, 'error', 'Item not in block.');
  end if;

  select is_correct into v_existing_correct
    from public.shelf_answers where block_id = p_block_id and question_id = v_qid;
  v_locked := b.mode = 'tutor' and v_existing_correct is not null;

  if p_item ? 'marked' then
    v_patch := v_patch || jsonb_build_object('marked', coalesce((p_item->>'marked')::boolean, false));
  end if;
  if jsonb_typeof(p_item->'struck') = 'array' then
    v_patch := v_patch || jsonb_build_object('struck', coalesce((
      select jsonb_agg(s) from (
        select s from jsonb_array_elements_text(p_item->'struck') as s where s ~ '^[A-F]$' limit 6
      ) t), '[]'::jsonb));
  end if;
  if p_item ? 'note' then
    v_patch := v_patch || jsonb_build_object('note', left(coalesce(p_item->>'note', ''), 4000));
  end if;
  if p_item ? 'time_sec' then
    v_patch := v_patch || jsonb_build_object('time_sec',
      greatest(0, least(36000, floor(coalesce((p_item->>'time_sec')::numeric, 0))::integer)));
  end if;

  select correct, choices, objective into q from public.shelf_questions where id = v_qid;
  if not v_locked and p_item ? 'selected' then
    v_sel := case when p_item->>'selected' ~ '^[A-F]$' then p_item->>'selected' end;
    v_patch := v_patch || jsonb_build_object(
      'selected', v_sel,
      'answered_at', case when v_sel is not null then now() end,
      'is_correct', case when v_sel is not null and (b.mode = 'timed' or p_submit) then v_sel = q.correct end);
  end if;

  v_res := public.shelf_block_mutate(uid, p_block_id, 'progress', p_index, p_elapsed, v_qid, v_patch);
  if v_res is null or coalesce((v_res->>'ok')::boolean, false) = false then
    return jsonb_build_object('ok', false, 'error', 'Could not save that. Try again.');
  end if;
  if not coalesce((v_res->>'applied')::boolean, false) then
    return jsonb_build_object('ok', true, 'reveal', null);
  end if;

  if b.mode = 'tutor' and (v_locked or (p_submit and v_sel is not null)) then
    return jsonb_build_object('ok', true, 'reveal', jsonb_build_object(
      'correct', q.correct, 'choices', q.choices, 'objective', q.objective));
  end if;
  return jsonb_build_object('ok', true, 'reveal', null);
end
$$;

-- ---------------------------------------------------------------------------
-- shelf_block_finish: suspendBlock ('suspend') and endBlock ('end').
-- A completed block is left as it is.
-- ---------------------------------------------------------------------------
create or replace function public.shelf_block_finish(
  p_block_id uuid,
  p_action text,
  p_index integer,
  p_elapsed integer
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  uid uuid := auth.uid();
  v_status text;
  v_res jsonb;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'error', 'Sign in first.');
  end if;
  if p_action not in ('suspend', 'end') then
    return jsonb_build_object('ok', false, 'error', 'bad_action');
  end if;
  select status into v_status from public.shelf_blocks where id = p_block_id and user_id = uid;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Block not found.');
  end if;
  if v_status = 'completed' then
    return jsonb_build_object('ok', true, 'applied', false, 'status', 'completed');
  end if;
  v_res := public.shelf_block_mutate(uid, p_block_id, p_action, p_index, p_elapsed, null, null);
  if v_res is null or coalesce((v_res->>'ok')::boolean, false) = false then
    return jsonb_build_object('ok', false, 'error', 'Could not save that. Try again.');
  end if;
  return v_res;
end
$$;

-- Signed-in players only (anonymous Supabase accounts are signed in too).
do $acl$
declare
  f text;
begin
  foreach f in array array[
    'public.shelf_bank(text)',
    'public.shelf_create_block(uuid, text, text, jsonb, text, text, uuid[])',
    'public.shelf_block_load(uuid)',
    'public.shelf_save_item(uuid, jsonb, integer, integer, boolean)',
    'public.shelf_block_finish(uuid, text, integer, integer)'
  ] loop
    execute format('revoke all on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then
      execute format('revoke all on function %s from anon', f);
    end if;
    if exists (select 1 from pg_roles where rolname = 'authenticated') then
      execute format('grant execute on function %s to authenticated', f);
    end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
end
$acl$;

comment on function public.shelf_bank(text) is 'Shelf/Step 1 bank for the apps: published item ids and labels, no content, plus the free-plan lock.';
comment on function public.shelf_create_block(uuid, text, text, jsonb, text, text, uuid[]) is 'Start a Shelf or Step 1 block for the caller (createBlock / createStep1Block). Idempotent on p_block_id.';
comment on function public.shelf_block_load(uuid) is 'One of the caller''s blocks with the web''s reveal rule (the block page).';
comment on function public.shelf_save_item(uuid, jsonb, integer, integer, boolean) is 'Save one item of the caller''s block (saveItem) through shelf_block_mutate.';
comment on function public.shelf_block_finish(uuid, text, integer, integer) is 'Suspend or end the caller''s block through shelf_block_mutate.';
