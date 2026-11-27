create or replace function commish_claim_code(p_league uuid, p_user uuid) returns text
language plpgsql security definer set search_path = public as $$
declare l leagues := must_commish(p_league); code text;
begin
  if not exists(select 1 from league_members where league_id = p_league and user_id = p_user) then raise exception 'No such team'; end if;
  code := upper(substr(md5(random()::text || clock_timestamp()::text || p_user::text), 1, 8));
  update league_members set claim_code = code where league_id = p_league and user_id = p_user;
  return code;
end $$;

grant execute on function commish_claim_code(uuid,uuid) to authenticated;
