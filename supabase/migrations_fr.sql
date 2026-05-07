-- ════════════════════════════════════════════════════════════════════
-- AKILI — MIGRATIONS COMPLÈTES SUPABASE
-- ────────────────────────────────────────────────────────────────────
-- À exécuter dans le SQL Editor de Supabase :
-- https://supabase.com/dashboard/project/xzhtkqjyjlxlyybvldrf/sql
--
-- Tout est en un seul fichier, idempotent (re-runnable sans casse).
-- ════════════════════════════════════════════════════════════════════


-- ════════════════════════════════════════════════════════════════════
-- 1. UTILITY — fonction set_updated_at (réutilisée partout)
-- ════════════════════════════════════════════════════════════════════

create or replace function public.set_updated_at()
returns trigger as $$
begin
  new.updated_at = now();
  return new;
end;
$$ language plpgsql;


-- ════════════════════════════════════════════════════════════════════
-- 2. PROFILES — Extension publique de auth.users
-- ════════════════════════════════════════════════════════════════════

create table if not exists public.utilisateurs (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text,
  avatar_url text,
  bio text,
  city text,
  plan text default 'atelier' check (plan in ('atelier', 'pro', 'team')),
  settings jsonb default '{"notifications":{"email":true,"push":false,"weekly_digest":true}}'::jsonb,
  two_factor_enabled boolean default false,
  language text default 'fr',
  timezone text default 'Africa/Cotonou',
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

-- Trigger : créer un profile quand un user s'inscrit
create or replace function public.handle_new_user()
returns trigger as $$
begin
  insert into public.utilisateurs (id, full_name, language, timezone)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email, '@', 1)),
    coalesce(new.raw_user_meta_data->>'language', 'fr'),
    coalesce(new.raw_user_meta_data->>'timezone', 'Africa/Cotonou')
  )
  on conflict (id) do nothing;
  return new;
end;
$$ language plpgsql security definer;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute procedure public.handle_new_user();

drop trigger if exists set_utilisateurs_updated_at on public.utilisateurs;
create trigger set_utilisateurs_updated_at
  before update on public.utilisateurs
  for each row execute procedure public.set_updated_at();


-- ════════════════════════════════════════════════════════════════════
-- 3. AUTOMATIONS — Cœur produit
-- ════════════════════════════════════════════════════════════════════

create table if not exists public.automatisations (
  id uuid default gen_random_uuid() primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  template_id text,
  name text not null,
  description text,
  category text check (category in ('files', 'email', 'invoicing', 'calendar', 'communication', 'devops', 'other')),
  command text,
  config jsonb default '{}'::jsonb,
  status text default 'brouillon' check (status in ('actif', 'planifié', 'brouillon', 'pause', 'échec')),
  is_favorite boolean default false,
  schedule_cron text,
  run_count integer default 0,
  estimated_savings_hours numeric default 0,
  last_run_at timestamptz,
  last_run_status text check (last_run_status in ('success', 'failed') or last_run_status is null),
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create index if not exists idx_automatisations_user_id     on public.automatisations(user_id);
create index if not exists idx_automatisations_status      on public.automatisations(status);
create index if not exists idx_automatisations_last_run    on public.automatisations(last_run_at desc nulls last);
create index if not exists idx_automatisations_user_status on public.automatisations(user_id, status);

drop trigger if exists set_automatisations_updated_at on public.automatisations;
create trigger set_automatisations_updated_at
  before update on public.automatisations
  for each row execute procedure public.set_updated_at();


-- ════════════════════════════════════════════════════════════════════
-- 4. AUTOMATION_RUNS — Historique d'exécutions
-- ════════════════════════════════════════════════════════════════════

create table if not exists public.executions (
  id uuid default gen_random_uuid() primary key,
  automation_id uuid not null references public.automatisations(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  status text not null check (status in ('running', 'success', 'failed')),
  trigger text default 'manual' check (trigger in ('manual', 'scheduled', 'webhook')),
  duration_ms integer,
  output jsonb,
  logs text,
  error_message text,
  started_at timestamptz default now(),
  finished_at timestamptz
);

create index if not exists idx_executions_automation  on public.executions(automation_id);
create index if not exists idx_executions_user        on public.executions(user_id);
create index if not exists idx_executions_started_at  on public.executions(started_at desc);
create index if not exists idx_executions_status      on public.executions(status);

-- Trigger : à la fin d'un run, met à jour l'automation parent
create or replace function public.update_automation_after_run()
returns trigger as $$
begin
  if new.status in ('success', 'failed') then
    update public.automatisations
    set
      run_count = run_count + 1,
      last_run_at = coalesce(new.finished_at, now()),
      last_run_status = new.status
    where id = new.automation_id;
  end if;
  return new;
end;
$$ language plpgsql security definer;

drop trigger if exists on_run_finished on public.executions;
create trigger on_run_finished
  after update on public.executions
  for each row
  when (old.status = 'running' and new.status in ('success', 'failed'))
  execute procedure public.update_automation_after_run();


-- ════════════════════════════════════════════════════════════════════
-- 5. CONNECTIONS — Intégrations OAuth
-- ════════════════════════════════════════════════════════════════════

create table if not exists public.connexions (
  id uuid default gen_random_uuid() primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  provider text not null,
  account_label text,
  status text default 'connected' check (status in ('connected', 'expired', 'revoked')),
  oauth_access_token_encrypted text,
  oauth_refresh_token_encrypted text,
  oauth_token_expires_at timestamptz,
  scopes text[],
  metadata jsonb default '{}'::jsonb,
  last_used_at timestamptz,
  created_at timestamptz default now(),

  unique (user_id, provider, account_label)
);

create index if not exists idx_connexions_user_id  on public.connexions(user_id);
create index if not exists idx_connexions_provider on public.connexions(provider);


-- ════════════════════════════════════════════════════════════════════
-- 6. NOTIFICATIONS — Centre de notifs
-- ════════════════════════════════════════════════════════════════════

create table if not exists public.notifications (
  id uuid default gen_random_uuid() primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  type text not null check (type in ('success', 'warning', 'info', 'error')),
  title text not null,
  description text,
  link_url text,
  metadata jsonb default '{}'::jsonb,
  read_at timestamptz,
  created_at timestamptz default now()
);

create index if not exists idx_notifications_user   on public.notifications(user_id, created_at desc);
create index if not exists idx_notifications_unread on public.notifications(user_id) where read_at is null;

-- Trigger : notif si run failed
create or replace function public.notify_on_failed_run()
returns trigger as $$
declare
  auto_name text;
begin
  if new.status = 'failed' then
    select name into auto_name from public.automatisations where id = new.automation_id;
    insert into public.notifications (user_id, type, title, description, link_url, metadata)
    values (
      new.user_id,
      'error',
      coalesce(auto_name, 'Une automatisation') || ' a échoué',
      coalesce(new.error_message, 'Une erreur est survenue lors de l''exécution.'),
      '/app/runs?run=' || new.id,
      jsonb_build_object('run_id', new.id, 'automation_id', new.automation_id)
    );
  end if;
  return new;
end;
$$ language plpgsql security definer;

drop trigger if exists on_run_failed_notify on public.executions;
create trigger on_run_failed_notify
  after update on public.executions
  for each row
  when (old.status = 'running' and new.status = 'failed')
  execute procedure public.notify_on_failed_run();


-- ════════════════════════════════════════════════════════════════════
-- 7. API KEYS + WEBHOOKS
-- ════════════════════════════════════════════════════════════════════

create table if not exists public.cles_api (
  id uuid default gen_random_uuid() primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  name text not null,
  key_prefix text not null,
  key_hash text not null unique,
  last_used_at timestamptz,
  expires_at timestamptz,
  revoked_at timestamptz,
  created_at timestamptz default now()
);

create index if not exists idx_cles_api_user on public.cles_api(user_id);

create table if not exists public.webhooks (
  id uuid default gen_random_uuid() primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  slug text unique not null,
  name text,
  description text,
  is_active boolean default true,
  trigger_count integer default 0,
  last_triggered_at timestamptz,
  created_at timestamptz default now()
);

create index if not exists idx_webhooks_user on public.webhooks(user_id);


-- ════════════════════════════════════════════════════════════════════
-- 8. TEMPLATES — Marketplace publique
-- ════════════════════════════════════════════════════════════════════

create table if not exists public.modeles (
  id text primary key,
  name text not null,
  description text,
  category text check (category in ('files', 'email', 'invoicing', 'calendar', 'communication', 'devops')),
  icon_name text,
  required_integrations text[],
  estimated_savings text,
  level text default 'simple',
  config_template jsonb default '{}'::jsonb,
  install_count integer default 0,
  is_published boolean default true,
  created_at timestamptz default now()
);

create index if not exists idx_modeles_category on public.modeles(category) where is_published = true;


-- ════════════════════════════════════════════════════════════════════
-- 9. SUBSCRIPTIONS — Abonnements Stripe
-- ════════════════════════════════════════════════════════════════════

create table if not exists public.abonnements (
  id uuid default gen_random_uuid() primary key,
  user_id uuid not null unique references auth.users(id) on delete cascade,
  stripe_customer_id text,
  stripe_subscription_id text,
  plan text not null check (plan in ('atelier', 'pro', 'team')),
  status text not null check (status in ('active', 'canceled', 'past_due', 'unpaid')),
  current_period_start timestamptz,
  current_period_end timestamptz,
  cancel_at_period_end boolean default false,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create index if not exists idx_abonnements_user on public.abonnements(user_id);

drop trigger if exists set_abonnements_updated_at on public.abonnements;
create trigger set_abonnements_updated_at
  before update on public.abonnements
  for each row execute procedure public.set_updated_at();


-- ════════════════════════════════════════════════════════════════════
-- 10. ROW LEVEL SECURITY — Activation + policies
-- ════════════════════════════════════════════════════════════════════

alter table public.utilisateurs        enable row level security;
alter table public.automatisations     enable row level security;
alter table public.executions enable row level security;
alter table public.connexions     enable row level security;
alter table public.notifications   enable row level security;
alter table public.cles_api        enable row level security;
alter table public.webhooks        enable row level security;
alter table public.abonnements   enable row level security;
alter table public.modeles       enable row level security;

-- Profiles
drop policy if exists "users_own_profile_read"   on public.utilisateurs;
create policy "users_own_profile_read"   on public.utilisateurs for select using (auth.uid() = id);
drop policy if exists "users_own_profile_update" on public.utilisateurs;
create policy "users_own_profile_update" on public.utilisateurs for update using (auth.uid() = id);

-- Automations
drop policy if exists "users_own_automations" on public.automatisations;
create policy "users_own_automations" on public.automatisations
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- Automation runs
drop policy if exists "users_own_runs" on public.executions;
create policy "users_own_runs" on public.executions
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- Connections
drop policy if exists "users_own_connections" on public.connexions;
create policy "users_own_connections" on public.connexions
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- Notifications
drop policy if exists "users_own_notifications_read"   on public.notifications;
create policy "users_own_notifications_read"   on public.notifications for select using (auth.uid() = user_id);
drop policy if exists "users_own_notifications_update" on public.notifications;
create policy "users_own_notifications_update" on public.notifications for update using (auth.uid() = user_id);
drop policy if exists "users_own_notifications_delete" on public.notifications;
create policy "users_own_notifications_delete" on public.notifications for delete using (auth.uid() = user_id);
drop policy if exists "users_own_notifications_insert" on public.notifications;
create policy "users_own_notifications_insert" on public.notifications for insert with check (auth.uid() = user_id);

-- API keys
drop policy if exists "users_own_api_keys" on public.cles_api;
create policy "users_own_api_keys" on public.cles_api
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- Webhooks
drop policy if exists "users_own_webhooks" on public.webhooks;
create policy "users_own_webhooks" on public.webhooks
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- Subscriptions (lecture seule depuis le client)
drop policy if exists "users_own_subscription_read" on public.abonnements;
create policy "users_own_subscription_read" on public.abonnements for select using (auth.uid() = user_id);

-- Templates : lecture publique pour utilisateurs connectés
drop policy if exists "templates_public_read" on public.modeles;
create policy "templates_public_read" on public.modeles
  for select using (is_published = true);


-- ════════════════════════════════════════════════════════════════════
-- 11. SEED — Les 20 templates de la marketplace
-- ════════════════════════════════════════════════════════════════════

insert into public.modeles (id, name, description, category, icon_name, required_integrations, estimated_savings, level) values
  ('t01', 'Renommer fichiers Drive en masse',          'Pattern : {date}_{client}_{type}.pdf',                 'files',         'folder-archive',   array['drive'],                       '2 h/sem',         'simple'),
  ('t02', 'Sauvegarder pièces jointes Gmail',          'Tri automatique par expéditeur dans Drive',            'files',         'mail',             array['gmail', 'drive'],              '1 h/sem',         'simple'),
  ('t03', 'Convertir images en PDF mensuel',           'Tous les 1ers du mois, génère un PDF récap',           'files',         'file-image',       array['drive'],                       '30 min/mois',     'simple'),
  ('t04', 'Compresser images > 1 Mo',                  'Watch un dossier, optimise sans perte visible',        'files',         'image',            array['drive'],                       '1 h/sem',         'simple'),
  ('t05', 'Backup hebdo Notion → Drive',                'Export markdown chaque dimanche soir',                 'files',         'file-digit',       array['notion', 'drive'],             '30 min/sem',      'simple'),
  ('t06', 'Réponse "vacances" automatique',            'Active entre deux dates, avec message custom',         'email',         'mail-check',       array['gmail'],                       '— confort',       'simple'),
  ('t07', 'Archiver emails > 30 jours',                'D''un label précis, avec recherche optionnelle',       'email',         'inbox',            array['gmail'],                       '30 min/sem',      'simple'),
  ('t08', 'Forward emails VIP vers Slack',             'Liste d''expéditeurs prioritaires → notif team',       'email',         'bell',             array['gmail', 'slack'],              '20 min/jour',     'simple'),
  ('t09', 'Facture PDF auto à chaque vente Stripe',    'Génère, sauvegarde dans Drive, envoie au client',      'invoicing',     'receipt',          array['stripe', 'drive', 'gmail'],    '4 h/mois',        'simple'),
  ('t10', 'Factures mensuelles depuis Sheets',         'Lit la feuille, génère 1 PDF par ligne',               'invoicing',     'file-spreadsheet', array['sheets', 'drive', 'gmail'],    '6 h/mois',        'simple'),
  ('t11', 'Relance impayés J+7 / J+15 / J+30',         'Email progressif aux clients en retard',               'invoicing',     'alert-circle',     array['stripe', 'gmail'],             '2 h/mois',        'simple'),
  ('t12', 'Récap quotidien Slack à 8h',                'Top 3 du jour depuis Google Calendar',                 'calendar',      'calendar',         array['calendar', 'slack'],           '5 min/jour',      'simple'),
  ('t13', 'Synchro Calendar → Notion',                  'Toutes les heures, met à jour la base',                'calendar',      'calendar-clock',   array['calendar', 'notion'],          '— confort',       'simple'),
  ('t14', 'Tracking temps de codage',                  'Toggl → Notion, par projet, chaque jour',              'calendar',      'timer',            array['toggl', 'notion'],             '— reporting',     'simple'),
  ('t15', 'Notif Discord pour nouvel abonné Stripe',   'Message dans #ventes à chaque souscription',           'communication', 'message-circle',   array['stripe', 'discord'],           '— confort',       'simple'),
  ('t16', 'Alerte Slack si Status Page down',          'Webhook entrant → notif urgente team',                 'communication', 'bell',             array['webhook', 'slack'],            '— réactivité',    'simple'),
  ('t17', 'Tweet quotidien à 9h',                       'Pioche dans une liste Notion préparée',                'communication', 'twitter',          array['notion', 'twitter'],           '30 min/jour',     'simple'),
  ('t18', 'Déploiement Vercel chaque vendredi 18h',    'GitHub → Vercel → Slack, avec rollback auto',          'devops',        'rocket',           array['github', 'vercel', 'slack'],   '1 h/sem',         'simple'),
  ('t19', 'Vérif SSL + alerte si < 14 jours',          'Cron quotidien sur tes domaines',                      'devops',        'shield-check',     array['cron', 'gmail'],               '— sécurité',      'simple'),
  ('t20', 'Backup BDD Postgres → S3 chaque nuit',      'pg_dump compressé + checksum vérifié',                 'devops',        'database-backup',  array['postgres', 's3'],              '— sécurité',      'simple')
on conflict (id) do update set
  name = excluded.name,
  description = excluded.description,
  category = excluded.category,
  icon_name = excluded.icon_name,
  required_integrations = excluded.required_integrations,
  estimated_savings = excluded.estimated_savings;


-- ════════════════════════════════════════════════════════════════════
-- 12. VUES UTILES (lecture optimisée)
-- ════════════════════════════════════════════════════════════════════

create or replace view public.stats_tableau_de_bord as
select
  user_id,
  count(*) filter (where status = 'actif')    as active_count,
  count(*) filter (where status = 'planifié') as scheduled_count,
  count(*) filter (where status = 'brouillon') as draft_count,
  count(*)                                     as total_count,
  sum(estimated_savings_hours)                 as total_savings_hours
from public.automatisations
group by user_id;

create or replace view public.executions_par_jour as
select
  user_id,
  date_trunc('day', started_at) as day,
  count(*)                                       as runs_count,
  count(*) filter (where status = 'success')     as success_count,
  count(*) filter (where status = 'failed')      as failed_count,
  avg(duration_ms) filter (where status = 'success') as avg_duration_ms
from public.executions
group by user_id, date_trunc('day', started_at);


-- ════════════════════════════════════════════════════════════════════
-- ✓ MIGRATIONS APPLIQUÉES
-- ────────────────────────────────────────────────────────────────────
-- Tables créées : 9
-- Indexes : 15
-- RLS policies : 14
-- Triggers : 6
-- Vues : 2
-- Templates seedés : 20
-- ════════════════════════════════════════════════════════════════════

-- Pour seeder le compte démo (à exécuter APRÈS création manuelle du
-- user demo@akili.app via Supabase Auth UI), voir :
-- DATABASE_SCHEMA.md → Migration 010 — Compte démo
