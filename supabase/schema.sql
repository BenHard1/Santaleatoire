-- =====================================================================
--  Santaléatoire — schéma Supabase
--  À coller tel quel dans Supabase > SQL Editor > New query > Run.
--  Ré-exécutable : il ne supprime aucune donnée existante.
--
--  Principe de confidentialité :
--   * toutes les tables vivent dans le schéma "private", qui n'est PAS
--     exposé par l'API Supabase : la clé publique du site ne peut rien lire.
--   * le site ne parle à la base qu'à travers les fonctions RPC ci-dessous.
--   * le tirage est fait dans la base, et chaque participant reçoit SON
--     résultat par mail. Aucune fonction ne renvoie le tirage à l'organisateur.
--   * un participant n'accède à son espace qu'avec le lien secret envoyé
--     dans SA boîte mail : connaître son email + pseudo ne suffit pas pour
--     usurper sa place (l'organisateur ne peut donc pas espionner).
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;
create extension if not exists pg_net;

create schema if not exists private;
revoke all on schema private from public;

-- ---------------------------------------------------------------------
--  Tables
-- ---------------------------------------------------------------------
create table if not exists private.settings (
  key   text primary key,
  value text not null default ''
);

insert into private.settings (key, value) values
  ('app_url',        'https://benhard1.github.io/Santaleatoire/'),
  ('email_provider', 'brevo'),          -- 'brevo' ou 'resend'
  ('email_api_key',  ''),               -- clé API du fournisseur de mails
  ('sender_email',   ''),               -- adresse expéditrice validée chez le fournisseur
  ('sender_name',    'Santaléatoire')
on conflict (key) do nothing;

create table if not exists private.events (
  id           uuid primary key default gen_random_uuid(),
  code         text not null unique,          -- code public du lien d'invitation
  admin_token  text not null unique,          -- secret de l'organisateur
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
  token      text not null unique,            -- secret du participant (envoyé par mail uniquement)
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

create table if not exists private.email_log (
  id         bigserial primary key,
  email      text not null,
  kind       text not null,
  request_id bigint,
  sent_at    timestamptz not null default now()
);
create index if not exists email_log_email_idx on private.email_log (email, sent_at);

alter table private.settings     enable row level security;
alter table private.events       enable row level security;
alter table private.participants enable row level security;
alter table private.assignments  enable row level security;
alter table private.email_log    enable row level security;

-- ---------------------------------------------------------------------
--  Fonctions internes (non exposées)
-- ---------------------------------------------------------------------
create or replace function private.setting(k text) returns text
language sql stable security definer set search_path = private as $$
  select coalesce((select value from private.settings where key = k), '');
$$;

create or replace function private.rand(nbytes int) returns text
language sql volatile set search_path = private, extensions as $$
  select translate(encode(extensions.gen_random_bytes(nbytes), 'base64'), '+/=', '-_');
$$;

create or replace function private.esc(t text) returns text
language sql immutable as $$
  select replace(replace(replace(replace(replace(coalesce(t, ''),
    '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), '"', '&quot;'), '''', '&#39;');
$$;

create or replace function private.nl2br(t text) returns text
language sql immutable as $$
  select replace(private.esc(t), E'\n', '<br>');
$$;

create or replace function private.base_url() returns text
language sql stable as $$
  select case when right(u, 1) = '/' then u else u || '/' end
  from (select private.setting('app_url') as u) s;
$$;

create or replace function private.norm_email(e text) returns text
language plpgsql immutable as $$
declare v text := lower(trim(coalesce(e, '')));
begin
  if v !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(v) > 200 then
    raise exception 'Adresse mail invalide : %', coalesce(e, '(vide)');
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

create or replace function private.budget_text(e private.events) returns text
language sql immutable as $$
  select case
    when e.budget_min is not null and e.budget_max is not null then e.budget_min || ' – ' || e.budget_max || ' €'
    when e.budget_max is not null then 'jusqu''à ' || e.budget_max || ' €'
    when e.budget_min is not null then 'au moins ' || e.budget_min || ' €'
    else 'libre' end;
$$;

-- Gabarit HTML des mails
create or replace function private.mail_layout(title text, inner_html text) returns text
language sql immutable as $$
  select '<div style="background:#fff6e5;padding:24px;font-family:Arial,Helvetica,sans-serif;color:#141414">'
      || '<div style="max-width:560px;margin:0 auto;background:#ffffff;border:3px solid #141414;border-radius:14px;box-shadow:6px 6px 0 #141414;padding:24px">'
      || '<div style="font-size:42px;line-height:1;margin-bottom:8px">🦝🎁</div>'
      || '<h1 style="font-size:24px;margin:0 0 16px 0">' || title || '</h1>'
      || inner_html
      || '<p style="margin-top:28px;font-size:12px;color:#666">Santaléatoire · le tirage au sort où même l''orga ne sait rien. '
      || 'Garde ce mail : les liens qu''il contient sont personnels, ne les transfère pas.</p>'
      || '</div></div>';
$$;

create or replace function private.button(href text, label text) returns text
language sql immutable as $$
  select '<p style="margin:20px 0"><a href="' || private.esc(href) || '" '
      || 'style="display:inline-block;background:#c6ff3d;color:#141414;text-decoration:none;font-weight:bold;'
      || 'padding:12px 20px;border:3px solid #141414;border-radius:10px">' || label || '</a></p>';
$$;

-- Envoi d'un mail via pg_net (envoyé au COMMIT de la transaction)
create or replace function private.send_mail(
  to_email text, subject text, title text, inner_html text, kind text, max_per_hour int default 10
) returns void language plpgsql security definer set search_path = private, extensions, public as $$
declare
  v_provider text := private.setting('email_provider');
  v_key      text := private.setting('email_api_key');
  v_from     text := private.setting('sender_email');
  v_name     text := coalesce(nullif(private.setting('sender_name'), ''), 'Santaléatoire');
  v_html     text := private.mail_layout(title, inner_html);
  v_req      bigint;
  v_recent   int;
begin
  if max_per_hour is not null then
    select count(*) into v_recent from private.email_log
     where email = to_email and sent_at > now() - interval '1 hour';
    if v_recent >= max_per_hour then
      raise exception 'Trop de mails envoyés à % ces dernières minutes, réessaie un peu plus tard', to_email;
    end if;
  end if;

  if v_key = '' or v_from = '' then
    raise exception 'Envoi de mails non configuré (voir README : email_api_key / sender_email)';
  end if;

  if v_provider = 'resend' then
    select net.http_post(
      url     := 'https://api.resend.com/emails',
      headers := jsonb_build_object('Authorization', 'Bearer ' || v_key, 'Content-Type', 'application/json'),
      body    := jsonb_build_object('from', v_name || ' <' || v_from || '>', 'to', jsonb_build_array(to_email),
                                    'subject', subject, 'html', v_html)
    ) into v_req;
  else -- brevo
    select net.http_post(
      url     := 'https://api.brevo.com/v3/smtp/email',
      headers := jsonb_build_object('api-key', v_key, 'Content-Type', 'application/json', 'Accept', 'application/json'),
      body    := jsonb_build_object('sender', jsonb_build_object('name', v_name, 'email', v_from),
                                    'to', jsonb_build_array(jsonb_build_object('email', to_email)),
                                    'subject', subject, 'htmlContent', v_html)
    ) into v_req;
  end if;

  insert into private.email_log (email, kind, request_id) values (to_email, kind, v_req);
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

-- Ajoute un participant (ou retrouve l'existant) et lui envoie son lien perso
create or replace function private.add_participant(e private.events, p_email text, p_pseudo text, p_send boolean)
returns void language plpgsql security definer set search_path = private as $$
declare
  v_email  text := private.norm_email(p_email);
  v_pseudo text := private.clean(p_pseudo, 30, 'Le pseudo');
  p        private.participants;
begin
  select * into p from private.participants where event_id = e.id and email = v_email;
  if not found then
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
  end if;

  if p_send then
    perform private.send_mail(
      p.email,
      'Ton lien perso pour « ' || e.name || ' »',
      'Bienvenue dans « ' || private.esc(e.name) || ' », ' || private.esc(p.pseudo) || ' !',
      '<p>Tu es bien inscrit·e. Voici ton lien <b>personnel et secret</b> : c''est lui qui te connecte, '
        || 'garde-le pour toi.</p>'
        || private.button(private.base_url() || '#/me/' || p.token, 'Mon espace participant')
        || '<p>Budget cadeau : <b>' || private.budget_text(e) || '</b>.</p>'
        || '<p>Tu peux y écrire quelques idées de cadeaux pour aider ton Santa mystère. '
        || 'Tu recevras un autre mail dès que ' || private.esc(e.admin_pseudo) || ' lancera le tirage.</p>',
      'join'
    );
  end if;
end $$;

-- ---------------------------------------------------------------------
--  API publique (appelée par le site via /rest/v1/rpc/...)
-- ---------------------------------------------------------------------

-- Création d'un événement. Renvoie le lien organisateur (et l'envoie aussi par mail).
create or replace function public.create_event(
  p_name text, p_admin_email text, p_admin_pseudo text,
  p_description text default '', p_budget_min int default null, p_budget_max int default null,
  p_event_date date default null, p_participate boolean default true
) returns jsonb language plpgsql security definer set search_path = private as $$
declare
  v_email text := private.norm_email(p_admin_email);
  e       private.events;
  v_links text;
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

  v_links := '<p>Ton événement est créé. Ce lien te permet de le <b>gérer</b> (inviter, modifier, lancer le tirage). '
          || 'Il ne montre jamais qui a tiré qui — même à toi.</p>'
          || private.button(private.base_url() || '#/admin/' || e.admin_token, 'Gérer l''événement')
          || '<p>Lien d''invitation à partager : <br><a href="' || private.base_url() || '#/join/' || e.code || '">'
          || private.base_url() || '#/join/' || e.code || '</a></p>';

  if p_participate then
    perform private.add_participant(e, v_email, e.admin_pseudo, false);
    v_links := v_links
          || '<p>Et comme tu participes aussi, voici ton espace <b>participant</b> (là où tu découvriras ta cible) :</p>'
          || private.button(private.base_url() || '#/me/'
               || (select token from private.participants where event_id = e.id and email = v_email), 'Mon espace participant');
  end if;

  perform private.send_mail(v_email, 'Ton Secret Santa « ' || e.name || ' » est prêt',
                            'Bravo ' || private.esc(e.admin_pseudo) || ', tu es l''orga de « ' || private.esc(e.name) || ' »',
                            v_links, 'create');

  return jsonb_build_object('code', e.code, 'admin_token', e.admin_token);
end $$;

-- Infos publiques d'un événement (page d'invitation)
create or replace function public.get_event(p_code text) returns jsonb
language plpgsql stable security definer set search_path = private as $$
declare e private.events;
begin
  select * into e from private.events where code = coalesce(p_code, '');
  if not found then raise exception 'Événement introuvable — vérifie le lien'; end if;
  return private.event_json(e) || jsonb_build_object(
    'pseudos', coalesce((select jsonb_agg(pseudo order by created_at) from private.participants where event_id = e.id), '[]'::jsonb));
end $$;

-- Rejoindre un événement : le lien perso part UNIQUEMENT par mail.
create or replace function public.join_event(p_code text, p_email text, p_pseudo text) returns jsonb
language plpgsql security definer set search_path = private as $$
declare e private.events;
begin
  select * into e from private.events where code = coalesce(p_code, '');
  if not found then raise exception 'Événement introuvable — vérifie le lien'; end if;
  perform private.add_participant(e, p_email, p_pseudo, true);
  return jsonb_build_object('ok', true);
end $$;

-- Renvoie par mail tous les liens associés à une adresse
create or replace function public.recover_links(p_email text) returns jsonb
language plpgsql security definer set search_path = private as $$
declare
  v_email text := private.norm_email(p_email);
  v_html  text := '';
  r       record;
begin
  for r in
    select e.name, e.status, 'admin' as role, e.admin_token as tok
      from private.events e where e.admin_email = v_email
    union all
    select e.name, e.status, 'me', p.token
      from private.participants p join private.events e on e.id = p.event_id where p.email = v_email
    order by 1, 3
  loop
    v_html := v_html || '<li style="margin-bottom:10px"><b>' || private.esc(r.name) || '</b> '
      || case when r.status = 'drawn' then '(tirage fait) ' else '' end
      || '— <a href="' || private.base_url() || '#/' || r.role || '/' || r.tok || '">'
      || case when r.role = 'admin' then 'gérer en tant qu''orga' else 'mon espace participant' end || '</a></li>';
  end loop;

  if v_html <> '' then
    perform private.send_mail(v_email, 'Tes liens Santaléatoire', 'Tes Secret Santa',
      '<p>Voici tous les événements liés à cette adresse :</p><ul style="padding-left:18px">' || v_html || '</ul>',
      'recover', 5);
  end if;
  -- même réponse que l'adresse soit connue ou non
  return jsonb_build_object('ok', true);
end $$;

-- Espace participant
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

-- Espace organisateur : jamais de tirage dans la réponse.
create or replace function public.get_admin(p_admin_token text) returns jsonb
language plpgsql stable security definer set search_path = private as $$
declare e private.events := private.event_by_admin(p_admin_token);
begin
  return private.event_json(e) || jsonb_build_object(
    'admin_email', e.admin_email,
    'participants', coalesce((
      select jsonb_agg(jsonb_build_object('id', x.id, 'pseudo', x.pseudo, 'email', x.email,
                                          'has_wishlist', x.wishlist <> '', 'joined_at', x.created_at) order by x.created_at)
        from private.participants x where x.event_id = e.id), '[]'::jsonb));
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

create or replace function public.invite_emails(p_admin_token text, p_emails text[], p_message text default '')
returns jsonb language plpgsql security definer set search_path = private as $$
declare
  e       private.events := private.event_by_admin(p_admin_token);
  v_email text;
  v_sent  int := 0;
  v_msg   text := private.clean(p_message, 500, 'Le message', false);
  v_list  text[];
begin
  if e.status <> 'open' then raise exception 'Le tirage a déjà eu lieu'; end if;
  select array_agg(distinct private.norm_email(x)) into v_list
    from unnest(coalesce(p_emails, '{}')) x where trim(x) <> '';
  if v_list is null then raise exception 'Aucune adresse à inviter'; end if;
  if (select count(*) from private.email_log l
       where l.kind = 'invite:' || e.id and l.sent_at > now() - interval '1 day') + cardinality(v_list) > 100 then
    raise exception 'Maximum 100 invitations par jour et par événement';
  end if;

  foreach v_email in array v_list loop
    continue when exists (select 1 from private.participants where event_id = e.id and email = v_email);
    perform private.send_mail(v_email,
      e.admin_pseudo || ' t''invite au Secret Santa « ' || e.name || ' »',
      'Tu es invité·e à « ' || private.esc(e.name) || ' » 🎁',
      '<p><b>' || private.esc(e.admin_pseudo) || '</b> organise un Secret Santa et compte sur toi.</p>'
        || case when v_msg <> '' then '<blockquote style="border-left:4px solid #ff4fa3;margin:12px 0;padding:4px 12px">'
                                       || private.nl2br(v_msg) || '</blockquote>' else '' end
        || case when e.description <> '' then '<p>' || private.nl2br(e.description) || '</p>' else '' end
        || '<p>Budget cadeau : <b>' || private.budget_text(e) || '</b>'
        || case when e.event_date is not null then ' · échange le <b>' || to_char(e.event_date, 'DD/MM/YYYY') || '</b>' else '' end
        || '</p>'
        || private.button(private.base_url() || '#/join/' || e.code, 'Je participe !')
        || '<p style="font-size:13px;color:#555">Il suffit de ton mail et d''un pseudo. Personne, pas même l''orga, '
        || 'ne verra qui tu as tiré.</p>',
      'invite:' || e.id, 3);
    v_sent := v_sent + 1;
  end loop;
  return jsonb_build_object('ok', true, 'sent', v_sent);
end $$;

-- Message à tous les participants
create or replace function public.broadcast(p_admin_token text, p_message text) returns jsonb
language plpgsql security definer set search_path = private as $$
declare
  e     private.events := private.event_by_admin(p_admin_token);
  v_msg text := private.clean(p_message, 1000, 'Le message');
  r     private.participants;
  n     int := 0;
begin
  if (select count(*) from private.email_log where kind = 'broadcast:' || e.id
        and sent_at > now() - interval '1 day') >= 5 * greatest(1, (select count(*) from private.participants where event_id = e.id)) then
    raise exception 'Maximum 5 messages groupés par jour';
  end if;
  for r in select * from private.participants where event_id = e.id loop
    perform private.send_mail(r.email, 'Message de ' || e.admin_pseudo || ' · ' || e.name,
      'Un mot de ' || private.esc(e.admin_pseudo),
      '<p>' || private.nl2br(v_msg) || '</p>'
        || private.button(private.base_url() || '#/me/' || r.token, 'Mon espace participant'),
      'broadcast:' || e.id, null);
    n := n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'sent', n);
end $$;

-- LE TIRAGE. Fait dans la base, envoyé par mail, jamais renvoyé à l'appelant.
create or replace function public.start_draw(p_admin_token text) returns jsonb
language plpgsql security definer set search_path = private as $$
declare
  e     private.events := private.event_by_admin(p_admin_token);
  ids   uuid[];
  n     int;
  i     int;
  g     private.participants;
  t     private.participants;
begin
  perform 1 from private.events where id = e.id for update;          -- verrou anti double-clic
  select * into e from private.events where id = e.id;
  if e.status <> 'open' then raise exception 'Le tirage a déjà été fait'; end if;

  -- mélange cryptographiquement aléatoire, puis un seul grand cercle :
  -- chacun offre au suivant -> personne ne se tire soi-même, pas de paires fermées.
  select array_agg(id order by gen_random_uuid()) into ids
    from private.participants where event_id = e.id;
  n := coalesce(cardinality(ids), 0);
  if n < 3 then raise exception 'Il faut au moins 3 participants pour lancer le tirage (vous êtes %)', n; end if;

  for i in 1..n loop
    insert into private.assignments (event_id, giver_id, receiver_id)
    values (e.id, ids[i], ids[(i % n) + 1]);
  end loop;

  update private.events set status = 'drawn', drawn_at = now() where id = e.id;

  for i in 1..n loop
    select * into g from private.participants where id = ids[i];
    select * into t from private.participants where id = ids[(i % n) + 1];
    perform private.send_mail(g.email,
      '🤫 Ton Secret Santa « ' || e.name || ' » : le tirage est fait',
      'Roulement de tambour, ' || private.esc(g.pseudo) || '…',
      '<p>Pour « ' || private.esc(e.name) || ' », tu offres un cadeau à :</p>'
        || '<p style="font-size:30px;font-weight:bold;background:#c6ff3d;border:3px solid #141414;border-radius:12px;'
        || 'padding:14px;text-align:center;margin:14px 0">' || private.esc(t.pseudo) || '</p>'
        || '<p>Budget : <b>' || private.budget_text(e) || '</b>'
        || case when e.event_date is not null then ' · échange le <b>' || to_char(e.event_date, 'DD/MM/YYYY') || '</b>' else '' end
        || '</p>'
        || case when t.wishlist <> '' then '<p>Ses idées :</p><blockquote style="border-left:4px solid #ff4fa3;margin:12px 0;padding:4px 12px">'
                                           || private.nl2br(t.wishlist) || '</blockquote>'
                else '<p>Pas encore d''idées de sa part — repasse sur ton espace, sa liste peut se remplir.</p>' end
        || private.button(private.base_url() || '#/me/' || g.token, 'Voir mon espace')
        || '<p><b>Chut.</b> Personne d''autre que toi ne connaît ce nom. Même pas l''orga.</p>',
      'draw', null);
  end loop;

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
    'get_event(text)', 'join_event(text,text,text)', 'recover_links(text)',
    'get_me(text)', 'update_me(text,text,text)', 'leave_event(text)',
    'get_admin(text)', 'update_event(text,text,text,integer,integer,date)',
    'remove_participant(text,uuid)', 'invite_emails(text,text[],text)',
    'broadcast(text,text)', 'start_draw(text)', 'delete_event(text)'
  ] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
