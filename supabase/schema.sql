-- =====================================================================
--  Santaléatoire — schéma Supabase (version sans mails)
--  À coller tel quel dans Supabase > SQL Editor > New query > Run.
--  Ré-exécutable : il ne supprime aucun événement existant.
--
--  * Les tables vivent dans le schéma "private", non exposé par l'API :
--    la clé publique du site ne peut qu'appeler les fonctions ci-dessous.
--  * Connexion = mail + pseudo.
--  * Le tirage est fait dans la base ; l'espace orga ne le montre jamais.
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

create schema if not exists private;
revoke all on schema private from public;

-- ---------------------------------------------------------------------
--  Tables
-- ---------------------------------------------------------------------
create table if not exists private.events (
  id           uuid primary key default gen_random_uuid(),
  code         text not null unique,          -- code public du lien d'invitation
  admin_token  text not null unique,          -- lien de l'orga
  name         text not null,
  description  text not null default '',
  budget_min   integer,
  budget_max   integer,
  event_date   date,
  admin_email  text not null,
  admin_pseudo text not null,
  status       text not null default 'open' check (status in ('open', 'drawn')),
  created_at   timestamptz not null default now(),
  drawn_at     timestamptz
);

create table if not exists private.participants (
  id         uuid primary key default gen_random_uuid(),
  event_id   uuid not null references private.events(id) on delete cascade,
  email      text not null,
  pseudo     text not null,
  token      text not null unique,
  wishlist   text not null default '',
  created_at timestamptz not null default now(),
  unique (event_id, email)
);
create unique index if not exists participants_event_pseudo_uq
  on private.participants (event_id, lower(pseudo));

create table if not exists private.assignments (
  event_id    uuid not null references private.events(id) on delete cascade,
  giver_id    uuid primary key references private.participants(id) on delete cascade,
  receiver_id uuid not null references private.participants(id) on delete cascade
);

-- Exclusions : giver ne peut pas tomber sur receiver
create table if not exists private.exclusions (
  event_id    uuid not null references private.events(id) on delete cascade,
  giver_id    uuid not null references private.participants(id) on delete cascade,
  receiver_id uuid not null references private.participants(id) on delete cascade,
  primary key (giver_id, receiver_id),
  check (giver_id <> receiver_id)
);

alter table private.events       enable row level security;
alter table private.exclusions   enable row level security;
alter table private.participants enable row level security;
alter table private.assignments  enable row level security;

-- Nettoyage de l'ancienne version avec mails, si elle avait été installée
drop function if exists public.recover_links(text);
drop function if exists public.invite_emails(text, text[], text);
drop function if exists public.broadcast(text, text);
drop function if exists private.send_mail(text, text, text, text, text, int);
drop function if exists private.mail_layout(text, text);
drop function if exists private.button(text, text);
drop function if exists private.add_participant(private.events, text, text, boolean);
drop function if exists private.base_url();
drop function if exists private.setting(text);
drop function if exists private.nl2br(text);
drop function if exists private.esc(text);
drop function if exists private.budget_text(private.events);
drop table if exists private.email_log;
drop table if exists private.settings;

-- ---------------------------------------------------------------------
--  Fonctions internes (non exposées)
-- ---------------------------------------------------------------------
create or replace function private.rand(nbytes int) returns text
language sql volatile set search_path = private, extensions as $$
  select translate(encode(extensions.gen_random_bytes(nbytes), 'base64'), '+/=', '-_');
$$;

create or replace function private.norm_email(e text) returns text
language plpgsql immutable as $$
declare v text := lower(trim(coalesce(e, '')));
begin
  if v !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(v) > 200 then
    raise exception 'Adresse mail invalide : %', coalesce(nullif(trim(e), ''), '(vide)');
  end if;
  return v;
end $$;

create or replace function private.clean(t text, maxlen int, label text, required boolean default true)
returns text language plpgsql immutable as $$
declare v text := trim(coalesce(t, ''));
begin
  if required and v = '' then
    raise exception '% est obligatoire', label;
  end if;
  if length(v) > maxlen then
    raise exception '% est trop long (% caractères max)', label, maxlen;
  end if;
  return v;
end $$;

create or replace function private.validate_budget(bmin int, bmax int) returns void
language plpgsql immutable as $$
begin
  if (bmin is not null and bmin < 0) or (bmax is not null and bmax < 0) then
    raise exception 'Le budget ne peut pas être négatif';
  end if;
  if bmin is not null and bmax is not null and bmin > bmax then
    raise exception 'Le budget minimum est plus grand que le maximum';
  end if;
  if coalesce(bmax, bmin, 0) > 100000 then
    raise exception 'Budget un peu ambitieux, non ?';
  end if;
end $$;

create or replace function private.event_json(e private.events) returns jsonb
language sql stable security definer set search_path = private as $$
  select jsonb_build_object(
    'code',         e.code,
    'name',         e.name,
    'description',  e.description,
    'budget_min',   e.budget_min,
    'budget_max',   e.budget_max,
    'event_date',   e.event_date,
    'admin_pseudo', e.admin_pseudo,
    'status',       e.status,
    'drawn_at',     e.drawn_at,
    'participant_count', (select count(*) from private.participants p where p.event_id = e.id)
  );
$$;

create or replace function private.event_by_admin(p_admin_token text) returns private.events
language plpgsql stable security definer set search_path = private as $$
declare e private.events;
begin
  select * into e from private.events where admin_token = coalesce(p_admin_token, '');
  if not found then raise exception 'Lien organisateur invalide ou événement supprimé'; end if;
  return e;
end $$;

-- Inscrit (ou reconnecte) quelqu'un dans un événement, renvoie son jeton
create or replace function private.join(e private.events, p_email text, p_pseudo text)
returns text language plpgsql security definer set search_path = private as $$
declare
  v_email  text := private.norm_email(p_email);
  v_pseudo text := private.clean(p_pseudo, 30, 'Le pseudo');
  p        private.participants;
begin
  select * into p from private.participants where event_id = e.id and email = v_email;
  if found then
    if lower(p.pseudo) <> lower(v_pseudo) then
      raise exception 'Ce mail est déjà inscrit avec un autre pseudo';
    end if;
    return p.token;                                   -- simple reconnexion
  end if;

  if e.status <> 'open' then
    raise exception 'Trop tard : le tirage de cet événement a déjà eu lieu';
  end if;
  if (select count(*) from private.participants where event_id = e.id) >= 200 then
    raise exception 'Cet événement est complet (200 participants max)';
  end if;
  if exists (select 1 from private.participants where event_id = e.id and lower(pseudo) = lower(v_pseudo)) then
    raise exception 'Le pseudo « % » est déjà pris dans cet événement', v_pseudo;
  end if;
  insert into private.participants (event_id, email, pseudo, token)
  values (e.id, v_email, v_pseudo, private.rand(24))
  returning * into p;
  return p.token;
end $$;

-- ---------------------------------------------------------------------
--  API publique (appelée par le site via /rest/v1/rpc/...)
-- ---------------------------------------------------------------------
create or replace function public.create_event(
  p_name text, p_admin_email text, p_admin_pseudo text,
  p_description text default '', p_budget_min int default null, p_budget_max int default null,
  p_event_date date default null, p_participate boolean default true
) returns jsonb language plpgsql security definer set search_path = private as $$
declare
  v_email text := private.norm_email(p_admin_email);
  e       private.events;
  v_me    text;
begin
  perform private.validate_budget(p_budget_min, p_budget_max);
  if (select count(*) from private.events where admin_email = v_email and created_at > now() - interval '1 day') >= 10 then
    raise exception 'Doucement ! 10 événements par jour maximum';
  end if;

  insert into private.events (code, admin_token, name, description, budget_min, budget_max, event_date, admin_email, admin_pseudo)
  values (private.rand(9), private.rand(24),
          private.clean(p_name, 80, 'Le nom de l''événement'),
          private.clean(p_description, 1000, 'La description', false),
          p_budget_min, p_budget_max, p_event_date, v_email,
          private.clean(p_admin_pseudo, 30, 'Le pseudo'))
  returning * into e;

  if p_participate then
    v_me := private.join(e, v_email, e.admin_pseudo);
  end if;

  return jsonb_build_object('code', e.code, 'admin_token', e.admin_token, 'me_token', v_me);
end $$;

-- Connexion : mail + pseudo -> tous les Secret Santa correspondants
create or replace function public.login(p_email text, p_pseudo text) returns jsonb
language plpgsql stable security definer set search_path = private as $$
declare
  v_email  text := private.norm_email(p_email);
  v_pseudo text := lower(private.clean(p_pseudo, 30, 'Le pseudo'));
  v_res    jsonb;
begin
  select coalesce(jsonb_agg(x order by x->>'created_at' desc, x->>'role'), '[]'::jsonb) into v_res from (
    select jsonb_build_object('role', 'admin', 'token', e.admin_token, 'name', e.name,
                              'status', e.status, 'created_at', e.created_at) x
      from private.events e
     where e.admin_email = v_email and lower(e.admin_pseudo) = v_pseudo
    union all
    select jsonb_build_object('role', 'me', 'token', p.token, 'name', e.name,
                              'status', e.status, 'created_at', e.created_at)
      from private.participants p join private.events e on e.id = p.event_id
     where p.email = v_email and lower(p.pseudo) = v_pseudo
  ) s;
  if v_res = '[]'::jsonb then
    raise exception 'Aucun Secret Santa trouvé avec ce mail et ce pseudo';
  end if;
  return v_res;
end $$;

create or replace function public.get_event(p_code text) returns jsonb
language plpgsql stable security definer set search_path = private as $$
declare e private.events;
begin
  select * into e from private.events where code = coalesce(p_code, '');
  if not found then raise exception 'Événement introuvable — vérifie le lien'; end if;
  return private.event_json(e) || jsonb_build_object(
    'pseudos', coalesce((select jsonb_agg(pseudo order by created_at) from private.participants where event_id = e.id), '[]'::jsonb));
end $$;

create or replace function public.join_event(p_code text, p_email text, p_pseudo text) returns jsonb
language plpgsql security definer set search_path = private as $$
declare e private.events;
begin
  select * into e from private.events where code = coalesce(p_code, '');
  if not found then raise exception 'Événement introuvable — vérifie le lien'; end if;
  return jsonb_build_object('token', private.join(e, p_email, p_pseudo));
end $$;

create or replace function public.get_me(p_token text) returns jsonb
language plpgsql stable security definer set search_path = private as $$
declare
  p private.participants;
  e private.events;
  t private.participants;
begin
  select * into p from private.participants where token = coalesce(p_token, '');
  if not found then raise exception 'Lien participant invalide (ou tu as quitté l''événement)'; end if;
  select * into e from private.events where id = p.event_id;
  select r.* into t from private.assignments a join private.participants r on r.id = a.receiver_id
   where a.giver_id = p.id;

  return jsonb_build_object(
    'event', private.event_json(e),
    'me', jsonb_build_object('pseudo', p.pseudo, 'email', p.email, 'wishlist', p.wishlist),
    'participants', coalesce((
      select jsonb_agg(jsonb_build_object('pseudo', x.pseudo, 'wishlist', x.wishlist, 'is_me', x.id = p.id) order by x.created_at)
        from private.participants x where x.event_id = e.id), '[]'::jsonb),
    'target', case when t.id is null then null
                   else jsonb_build_object('pseudo', t.pseudo, 'wishlist', t.wishlist) end
  );
end $$;

create or replace function public.update_me(p_token text, p_pseudo text, p_wishlist text) returns jsonb
language plpgsql security definer set search_path = private as $$
declare
  p private.participants;
  v_pseudo text := private.clean(p_pseudo, 30, 'Le pseudo');
begin
  select * into p from private.participants where token = coalesce(p_token, '');
  if not found then raise exception 'Lien participant invalide'; end if;
  if exists (select 1 from private.participants
              where event_id = p.event_id and id <> p.id and lower(pseudo) = lower(v_pseudo)) then
    raise exception 'Le pseudo « % » est déjà pris', v_pseudo;
  end if;
  update private.participants
     set pseudo = v_pseudo, wishlist = private.clean(p_wishlist, 1000, 'Ta liste d''idées', false)
   where id = p.id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.leave_event(p_token text) returns jsonb
language plpgsql security definer set search_path = private as $$
declare p private.participants;
begin
  select * into p from private.participants where token = coalesce(p_token, '');
  if not found then raise exception 'Lien participant invalide'; end if;
  if (select status from private.events where id = p.event_id) <> 'open' then
    raise exception 'Le tirage a eu lieu : impossible de partir maintenant, quelqu''un compte sur toi !';
  end if;
  delete from private.participants where id = p.id;
  return jsonb_build_object('ok', true);
end $$;

-- Espace orga : jamais de tirage dans la réponse.
create or replace function public.get_admin(p_admin_token text) returns jsonb
language plpgsql stable security definer set search_path = private as $$
declare e private.events := private.event_by_admin(p_admin_token);
begin
  return private.event_json(e) || jsonb_build_object(
    'admin_email', e.admin_email,
    'participants', coalesce((
      select jsonb_agg(jsonb_build_object('id', x.id, 'pseudo', x.pseudo, 'email', x.email,
                                          'has_wishlist', x.wishlist <> '', 'joined_at', x.created_at) order by x.created_at)
        from private.participants x where x.event_id = e.id), '[]'::jsonb),
    'exclusions', coalesce((
      select jsonb_agg(jsonb_build_object('giver_id', x.giver_id, 'receiver_id', x.receiver_id))
        from private.exclusions x where x.event_id = e.id), '[]'::jsonb));
end $$;

create or replace function public.update_event(
  p_admin_token text, p_name text, p_description text,
  p_budget_min int default null, p_budget_max int default null, p_event_date date default null
) returns jsonb language plpgsql security definer set search_path = private as $$
declare e private.events := private.event_by_admin(p_admin_token);
begin
  perform private.validate_budget(p_budget_min, p_budget_max);
  update private.events
     set name = private.clean(p_name, 80, 'Le nom de l''événement'),
         description = private.clean(p_description, 1000, 'La description', false),
         budget_min = p_budget_min, budget_max = p_budget_max, event_date = p_event_date
   where id = e.id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.remove_participant(p_admin_token text, p_participant_id uuid) returns jsonb
language plpgsql security definer set search_path = private as $$
declare e private.events := private.event_by_admin(p_admin_token);
begin
  if e.status <> 'open' then raise exception 'Le tirage a eu lieu, la liste est figée'; end if;
  delete from private.participants where id = p_participant_id and event_id = e.id;
  return jsonb_build_object('ok', true);
end $$;

-- Exclusions (couples, etc.) gérées par l'orga
create or replace function public.add_exclusion(p_admin_token text, p_giver uuid, p_receiver uuid, p_both boolean default true)
returns jsonb language plpgsql security definer set search_path = private as $$
declare e private.events := private.event_by_admin(p_admin_token);
begin
  if e.status <> 'open' then raise exception 'Le tirage a eu lieu, les exclusions sont figées'; end if;
  if p_giver = p_receiver then raise exception 'Choisis deux personnes différentes'; end if;
  if (select count(*) from private.participants where event_id = e.id and id in (p_giver, p_receiver)) <> 2 then
    raise exception 'Participant introuvable dans cet événement';
  end if;
  insert into private.exclusions (event_id, giver_id, receiver_id) values (e.id, p_giver, p_receiver)
  on conflict do nothing;
  if p_both then
    insert into private.exclusions (event_id, giver_id, receiver_id) values (e.id, p_receiver, p_giver)
    on conflict do nothing;
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.remove_exclusion(p_admin_token text, p_giver uuid, p_receiver uuid, p_both boolean default true)
returns jsonb language plpgsql security definer set search_path = private as $$
declare e private.events := private.event_by_admin(p_admin_token);
begin
  if e.status <> 'open' then raise exception 'Le tirage a eu lieu, les exclusions sont figées'; end if;
  delete from private.exclusions
   where event_id = e.id
     and ((giver_id = p_giver and receiver_id = p_receiver)
       or (p_both and giver_id = p_receiver and receiver_id = p_giver));
  return jsonb_build_object('ok', true);
end $$;

-- LE TIRAGE. Fait dans la base, jamais renvoyé à l'orga.
create or replace function public.start_draw(p_admin_token text) returns jsonb
language plpgsql security definer set search_path = private as $$
declare
  e         private.events := private.event_by_admin(p_admin_token);
  base      uuid[];
  ids       uuid[];
  givers    uuid[];
  receivers uuid[];
  v_ex      jsonb;
  n         int;
  i         int;
  att       int;
  ok        boolean := false;
begin
  perform 1 from private.events where id = e.id for update;          -- verrou anti double-clic
  select * into e from private.events where id = e.id;
  if e.status <> 'open' then raise exception 'Le tirage a déjà été fait'; end if;

  select array_agg(id order by created_at) into base from private.participants where event_id = e.id;
  n := coalesce(cardinality(base), 0);
  if n < 3 then raise exception 'Il faut au moins 3 participants pour lancer le tirage (vous êtes %)', n; end if;

  select coalesce(jsonb_object_agg(giver_id::text || '>' || receiver_id::text, true), '{}'::jsonb)
    into v_ex from private.exclusions where event_id = e.id;

  -- 1) Idéal : un seul grand cercle mélangé (chacun offre au suivant).
  for att in 1..3000 loop
    select array_agg(x order by gen_random_uuid()) into ids from unnest(base) x;
    ok := true;
    for i in 1..n loop
      if v_ex ? (ids[i]::text || '>' || ids[(i % n) + 1]::text) then ok := false; exit; end if;
    end loop;
    if ok then
      givers := ids;
      receivers := ids[2:n] || ids[1];
      exit;
    end if;
  end loop;

  -- 2) Sinon : n'importe quelle permutation valide (plusieurs petits cercles possibles).
  if not ok then
    for att in 1..20000 loop
      select array_agg(x order by gen_random_uuid()) into ids from unnest(base) x;
      ok := true;
      for i in 1..n loop
        if base[i] = ids[i] or v_ex ? (base[i]::text || '>' || ids[i]::text) then ok := false; exit; end if;
      end loop;
      if ok then
        givers := base;
        receivers := ids;
        exit;
      end if;
    end loop;
  end if;

  if not ok then
    raise exception 'Impossible de trouver un tirage qui respecte toutes les exclusions. Retire-en quelques-unes.';
  end if;

  for i in 1..n loop
    insert into private.assignments (event_id, giver_id, receiver_id)
    values (e.id, givers[i], receivers[i]);
  end loop;

  update private.events set status = 'drawn', drawn_at = now() where id = e.id;
  return jsonb_build_object('ok', true, 'count', n);
end $$;

create or replace function public.delete_event(p_admin_token text) returns jsonb
language plpgsql security definer set search_path = private as $$
declare e private.events := private.event_by_admin(p_admin_token);
begin
  delete from private.events where id = e.id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------
--  Droits : seule l'API ci-dessus est appelable avec la clé publique
-- ---------------------------------------------------------------------
revoke all on all functions in schema private from public;
do $$
declare f text;
begin
  foreach f in array array[
    'create_event(text,text,text,text,integer,integer,date,boolean)',
    'login(text,text)', 'get_event(text)', 'join_event(text,text,text)',
    'get_me(text)', 'update_me(text,text,text)', 'leave_event(text)',
    'get_admin(text)', 'update_event(text,text,text,integer,integer,date)',
    'remove_participant(text,uuid)', 'start_draw(text)', 'delete_event(text)',
    'add_exclusion(text,uuid,uuid,boolean)', 'remove_exclusion(text,uuid,uuid,boolean)'
  ] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
