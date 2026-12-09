-- reactivation-agent: tables. Applied to each environment's own database
-- (reactivation_agent_staging, reactivation_agent). Idempotent: safe to re-run.

create table if not exists lead (
  id            bigint generated always as identity primary key,
  ref           text not null unique,                   -- e.g. L07; test leads: <run>-<case>
  name          text not null,
  email         text not null,
  subject       text not null,                          -- subject id from the fact table, e.g. bio_gcse
  year          int  not null check (year between 7 and 13),
  tz            text not null default 'Asia/Hong_Kong',
  consent       boolean not null default false,
  status        text not null default 'active'
                check (status in ('active', 'snoozed', 'opted_out', 'staff', 'closed')),
  snooze_until  date,
  earlier       text,                                   -- what they asked and were told before (short)
  slot_scope    text not null default 'main',           -- which slot set this lead sees (tests get their own)
  is_test       boolean generated always as (email ~* '^test\+[^@]*@example\.com$') stored,
  opted_out_at  timestamptz,
  created_at    timestamptz not null default now()
);
create unique index if not exists lead_email on lead (lower(email));

create table if not exists conversation (
  id               bigint generated always as identity primary key,
  lead_id          bigint not null unique references lead (id),   -- one reactivation per lead
  gmail_thread_id  text unique,
  outcome          text not null default 'open'
                   check (outcome in ('open', 'held', 'booked', 'snoozed', 'opted_out', 'staff', 'no_reply')),
  checkin_at       timestamptz,
  last_inbound_at  timestamptz,
  last_outbound_at timestamptz,
  followups        int not null default 0 check (followups between 0 and 2),          -- N9
  inbound_turns    int not null default 0,
  cost_usd         numeric(10, 6) not null default 0,
  staff_reason     text,
  staff_summary    text,
  created_at       timestamptz not null default now()
);

create table if not exists turn (
  id               bigint generated always as identity primary key,
  conversation_id  bigint not null references conversation (id),
  direction        text not null check (direction in ('in', 'out')),
  kind             text not null check (kind in ('reply', 'checkin', 'followup')),
  message_id       text unique,                         -- inbound: Gmail message id = dedupe key
  in_reply_to      bigint references turn (id),         -- outbound reply: the inbound turn it answers
  followup_no      int check (followup_no in (1, 2)),
  body             text not null,
  status           text not null default 'received'
                   check (status in ('received', 'done', 'failed', 'blocked', 'skipped')),
  route            text,                                -- inbound: how ② routed it
  flags            text[] not null default '{}',
  facts_version    int,
  steps            int not null default 0,              -- tool calls proposed in this turn
  messages         json,                                -- the agent loop's Converse messages (json: keeps order)
  cost_usd         numeric(10, 6) not null default 0,
  blocked_reasons  text[],
  draft_id         text,
  draft_error      text,
  drafted_at       timestamptz,
  error            text,
  n8n_execution_id text,
  received_at      timestamptz not null default now(),
  processed_at     timestamptz
);
create unique index if not exists turn_one_checkin on turn (conversation_id) where kind = 'checkin';
create unique index if not exists turn_followup on turn (conversation_id, followup_no) where kind = 'followup';
create unique index if not exists turn_one_answer on turn (in_reply_to) where in_reply_to is not null;
create index if not exists turn_conversation on turn (conversation_id, id);
create index if not exists turn_execution on turn (n8n_execution_id);

create table if not exists slot (
  id         text primary key,                          -- <scope>:<subject>-<date>
  scope      text not null default 'main',
  subject    text not null,
  starts_at  timestamptz not null,
  ends_at    timestamptz not null,
  taken      boolean not null default false              -- booked outside this flow
);
create index if not exists slot_scope_subject on slot (scope, subject, starts_at);

create table if not exists hold (
  id          bigint generated always as identity primary key,
  lead_id     bigint not null references lead (id),
  slot_id     text not null references slot (id),
  turn_id     bigint references turn (id),
  status      text not null default 'active'
              check (status in ('active', 'released', 'booked', 'expired', 'declined')),
  created_at  timestamptz not null default now(),
  expires_at  timestamptz not null,
  decided_at  timestamptz,
  decided_by  text,
  review_token text not null default replace(gen_random_uuid()::text, '-', '')   -- the staff review link's key
);
create unique index if not exists hold_one_per_lead on hold (lead_id) where status = 'active';               -- N3
create unique index if not exists hold_one_per_slot on hold (slot_id) where status in ('active', 'booked');  -- N3

create table if not exists tool_call (
  id        bigint generated always as identity primary key,
  turn_id   bigint not null references turn (id),
  step      int not null,
  name      text not null,
  args      json,
  allowed   boolean not null,
  refusal   text,
  result    json,
  at        timestamptz not null default now(),
  unique (turn_id, step)
);

create table if not exists model_call (
  id             bigint generated always as identity primary key,
  turn_id        bigint not null references turn (id),
  stage          text not null,                         -- screen, risk, agent, verify, checkin
  seq            int not null,
  model          text not null,
  input_tokens   int not null default 0,
  output_tokens  int not null default 0,
  cost_usd       numeric(10, 6) not null default 0,
  at             timestamptz not null default now(),
  unique (turn_id, stage, seq)
);

-- added after the first apply (idempotent)
alter table hold add column if not exists review_token text not null default replace(gen_random_uuid()::text, '-', '');

-- Per-environment settings (not secrets): reply_to is the address parents' replies go to. Staging uses the
-- mailbox's +staging address so replies reach Enquiry Desk's staging adapter (decisions/008). Kept here, not in
-- the workflow, so no mailbox address is ever in an export.
create table if not exists setting (key text primary key, value text not null);
create or replace function setting(p_key text) returns text language sql stable as
  $$ select value from setting where key = p_key $$;
