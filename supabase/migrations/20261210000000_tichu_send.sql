-- Peer messages go through tichu_send, which sets their "from" to the
-- sender's user id. A host trusts "from" to tell its guests apart (an
-- access token is bound to the device that joined with it), so a device
-- must not be able to send in another's name, as it could when it
-- broadcast to an inbox directly.

create or replace function public.tichu_send(p_to uuid, p_message jsonb)
returns void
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
    if jsonb_typeof(p_message) <> 'object' then
        raise exception 'A message is a JSON object.';
    end if;
    if octet_length(p_message::text) > 65536 then
        raise exception 'Message too large.';
    end if;
    perform realtime.send(
        p_message || jsonb_build_object('from', v_user::text),
        'msg',
        'tichu-inbox:' || p_to::text,
        true
    );
end;
$$;

revoke all on function public.tichu_send(uuid, jsonb) from public, anon;
grant execute on function public.tichu_send(uuid, jsonb) to authenticated;

-- Inboxes are only written through tichu_send.
drop policy if exists "tichu inbox: signed-in users send" on realtime.messages;
