-- Peer-hosted multiplayer. The player who creates a game runs it on their
-- own device (TableAuthority); the other players reach that device through
-- Supabase Realtime. Supabase only finds games and relays messages:
--
-- * tichu_hosted_games: the games hosts are running, so others can list
--   the public ones and turn a join code into the host's user id. Hosts
--   refresh their rows every few seconds; a row older than 45 s belongs to
--   a host that closed the app and is neither listed nor found.
-- * Realtime inboxes: every device listens on the private broadcast topic
--   'tichu-inbox:<its auth user id>'. Any signed-in user may send to an
--   inbox, only its owner receives from it, so an access token or a hand
--   sent to a player reaches nobody else.

create table if not exists public.tichu_hosted_games (
    join_code text primary key check (join_code ~ '^[0-9]{5}$'),
    host_user_id uuid not null references auth.users (id) on delete cascade,
    is_public boolean not null,
    -- The open games list entry (GameLobbyListEntryDto).
    listing jsonb not null check (octet_length(listing::text) <= 2048),
    updated_at timestamptz not null default now()
);

alter table public.tichu_hosted_games enable row level security;

-- Everyone signed in lists the live public games. Rows are only written
-- through the functions below, which check the caller.
revoke all on public.tichu_hosted_games from anon, authenticated;
grant select on public.tichu_hosted_games to authenticated;

drop policy if exists "hosted games: live public games are listed"
    on public.tichu_hosted_games;
create policy "hosted games: live public games are listed"
    on public.tichu_hosted_games
    for select to authenticated
    using (is_public and updated_at > now() - interval '45 seconds');

-- Registers or refreshes the caller's game under p_join_code. False when
-- another live host holds that code (the caller then picks another one).
create or replace function public.tichu_host_game(
    p_join_code text,
    p_is_public boolean,
    p_listing jsonb
) returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user uuid := auth.uid();
begin
    if v_user is null then
        raise exception 'Not signed in.';
    end if;
    -- Rows of hosts gone for a while are of no use to anyone.
    delete from public.tichu_hosted_games
        where updated_at < now() - interval '1 hour';
    insert into public.tichu_hosted_games as g
        (join_code, host_user_id, is_public, listing, updated_at)
    values (p_join_code, v_user, p_is_public, p_listing, now())
    on conflict (join_code) do update
        set host_user_id = excluded.host_user_id,
            is_public = excluded.is_public,
            listing = excluded.listing,
            updated_at = excluded.updated_at
        where g.host_user_id = v_user
            or g.updated_at < now() - interval '45 seconds';
    return found;
end;
$$;

-- Removes the caller's game (closed, started or left by the host).
create or replace function public.tichu_unhost_game(p_join_code text)
returns void
language sql
security definer
set search_path = ''
as $$
    delete from public.tichu_hosted_games
        where join_code = p_join_code and host_user_id = auth.uid();
$$;

-- The user id of the live host of p_join_code (public or private), or null.
create or replace function public.tichu_find_hosted_game(p_join_code text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select host_user_id from public.tichu_hosted_games
        where join_code = p_join_code
            and updated_at > now() - interval '45 seconds';
$$;

revoke all on function public.tichu_host_game(text, boolean, jsonb),
    public.tichu_unhost_game(text),
    public.tichu_find_hosted_game(text) from public, anon;
grant execute on function public.tichu_host_game(text, boolean, jsonb),
    public.tichu_unhost_game(text),
    public.tichu_find_hosted_game(text) to authenticated;

drop policy if exists "tichu inbox: owner receives" on realtime.messages;
create policy "tichu inbox: owner receives" on realtime.messages
    for select to authenticated
    using (
        realtime.messages.extension = 'broadcast'
        and realtime.topic() = 'tichu-inbox:' || (select auth.uid())::text
    );

drop policy if exists "tichu inbox: signed-in users send" on realtime.messages;
create policy "tichu inbox: signed-in users send" on realtime.messages
    for insert to authenticated
    with check (
        realtime.messages.extension = 'broadcast'
        and realtime.topic() like 'tichu-inbox:%'
    );
