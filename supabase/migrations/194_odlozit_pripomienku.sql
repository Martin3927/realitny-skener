-- Odložiť pripomienku (z vyskakovacieho okna, z Prehľadu aj zo zvončeka): o 15 min, o hodinu, na zajtra…
-- Mení len čas – text, druh a to, čoho sa pripomienka týka, ostávajú. Upozornenie do mobilu (push) príde znova
-- v novom čase; e-mail znova len pri obyčajnej pripomienke (ako pri úprave času vo formulári).
create or replace function public.odlozit_pripomienku(p_id bigint, p_cas timestamptz) returns void
language plpgsql security definer set search_path = public as $$
declare r pripomienky%rowtype;
begin
  perform _over_aktivny();
  if p_cas is null or p_cas < now() - interval '1 minute' then raise exception 'Pripomienku sa dá odložiť len do budúcnosti.'; end if;
  if p_cas > now() + interval '1 year' then raise exception 'Pripomienku sa dá odložiť najviac o rok.'; end if;
  select * into r from pripomienky where id = p_id and zrusena is null for update;
  if not found then raise exception 'Pripomienka neexistuje.'; end if;
  if r.makler_id <> auth.uid() and r.vytvoril is distinct from auth.uid() and not ja_admin() then
    raise exception 'Túto pripomienku nemôžete odložiť.';
  end if;
  update pripomienky set cas = p_cas, hotovo = null, push_odoslany = null,
    email_odoslany = case when coalesce(r.druh, 'pripomienka') = 'pripomienka' then null else email_odoslany end,
    email_chyba = case when coalesce(r.druh, 'pripomienka') = 'pripomienka' then null else email_chyba end
  where id = p_id;
end $$;
revoke execute on function public.odlozit_pripomienku(bigint, timestamptz) from public, anon;
grant execute on function public.odlozit_pripomienku(bigint, timestamptz) to authenticated;
