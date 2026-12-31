-- Limits on what one signed-in user can store, so that nobody can fill the
-- database or take all the join codes. An anonymous sign-in counts as a user.

-- Client logs: at most 5000 rows a day per device (the busiest so far wrote
-- 781), and short ids. The server sets the time, so it cannot be backdated.
alter table public.tichu_client_logs
    drop constraint if exists tichu_client_logs_match_id_size,
    drop constraint if exists tichu_client_logs_player_id_size;
alter table public.tichu_client_logs
    add constraint tichu_client_logs_match_id_size
        check (char_length(match_id) <= 64),
    add constraint tichu_client_logs_player_id_size
        check (char_length(player_id) <= 64);

create index if not exists tichu_client_logs_owner_idx
    on public.tichu_client_logs (owner, created_at);

create or replace function public.tichu_client_logs_owner_quota()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    new.created_at := now();
    if (
        select count(*) from public.tichu_client_logs
        where owner = new.owner and created_at > now() - interval '1 day'
    ) >= 5000 then
        raise exception 'client log quota reached (5000 per day)'
            using errcode = 'check_violation';
    end if;
    return new;
end;
$$;

revoke all on function public.tichu_client_logs_owner_quota()
    from public, anon, authenticated;

drop trigger if exists tichu_client_logs_owner_quota
    on public.tichu_client_logs;
create trigger tichu_client_logs_owner_quota
    before insert on public.tichu_client_logs
    for each row execute function public.tichu_client_logs_owner_quota();

-- Hosted games: at most 20 live ones per host. Otherwise the function is as
-- in 20261209000000_tichu_hosted_games.sql.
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
    -- Calls of one user wait for each other, so none slips past the count.
    perform pg_advisory_xact_lock(hashtextextended(v_user::text, 0));
    -- Rows of hosts gone for a while are of no use to anyone.
    delete from public.tichu_hosted_games
        where updated_at < now() - interval '1 hour';
    if (
        select count(*) from public.tichu_hosted_games
        where host_user_id = v_user
            and join_code <> p_join_code
            and updated_at > now() - interval '45 seconds'
    ) >= 20 then
        raise exception 'Too many hosted games (20 per player).';
    end if;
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
