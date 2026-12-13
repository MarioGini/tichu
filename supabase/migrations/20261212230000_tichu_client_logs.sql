-- Diagnostics the app sends from a player's device, e.g. why auto-pass
-- passed or not on each turn (lib/services/diagnostics/client_log.dart):
--   select created_at, data from public.tichu_client_logs
--   where match_id = '<match id>' and kind = 'auto-pass' order by id;
-- Rows only ever come from the device that wrote them; reading is for the
-- project owner (service role / SQL editor).
create table if not exists public.tichu_client_logs (
    id bigint generated always as identity primary key,
    owner uuid default auth.uid(),
    match_id text not null,
    player_id text not null,
    kind text not null,
    data jsonb not null,
    created_at timestamptz not null default timezone('utc', now()),
    constraint tichu_client_logs_kind_size check (char_length(kind) <= 40),
    constraint tichu_client_logs_data_size check (pg_column_size(data) <= 8192)
);

create index if not exists tichu_client_logs_match_idx
    on public.tichu_client_logs (match_id, id);

alter table public.tichu_client_logs enable row level security;

drop policy if exists "client logs: owner inserts" on public.tichu_client_logs;
create policy "client logs: owner inserts" on public.tichu_client_logs
    for insert to authenticated with check (owner = auth.uid());
