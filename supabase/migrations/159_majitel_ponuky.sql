-- =====================================================================
-- 159: Majiteľ v ponuke – meno a priezvisko zvlášť, spoluvlastníci, súhlas GDPR
--  * majitel_meno ostáva celé meno (používajú ho reporty, recenzie, výročie, obchody) – skladá sa z mena a priezviska
--  * spoluvlastnici = [{meno, telefon, email, podiel}], najviac 10
--  * súhlas so spracovaním osobných údajov: gdpr_suhlas + gdpr_datum
--  * povinné meno, priezvisko a telefón pri nových ponukách stráži formulár (importy a prevzatia zo skenera nie)
--  * podpísanú dohodu o sprostredkovaní (PDF) ukladá formulár do dokumentov ponuky s druhom „dohoda“
-- =====================================================================
alter table public.nehnutelnosti_interne add column if not exists majitel_krstne text;
alter table public.nehnutelnosti_interne add column if not exists majitel_priezvisko text;
alter table public.nehnutelnosti_interne add column if not exists spoluvlastnici jsonb not null default '[]';
alter table public.nehnutelnosti_interne add column if not exists gdpr_suhlas boolean not null default false;
alter table public.nehnutelnosti_interne add column if not exists gdpr_datum date;
alter table public.nehnutelnosti_interne drop constraint if exists interne_spoluvlastnici_pole;
alter table public.nehnutelnosti_interne add constraint interne_spoluvlastnici_pole
  check (jsonb_typeof(spoluvlastnici) = 'array' and jsonb_array_length(spoluvlastnici) <= 10 and length(spoluvlastnici::text) <= 6000);

create or replace function public.ulozit_majitela(p_id bigint, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare n nehnutelnosti; v_k text; v_p text; v_sv jsonb;
begin
  perform _over_aktivny();
  select * into n from nehnutelnosti where id = p_id;
  if not found or n.kancelaria_id <> aktivna_kancelaria() then raise exception 'Ponuka sa nenašla.'; end if;
  if not ja_admin() and n.makler_id is distinct from auth.uid() then raise exception 'Upraviť môže len zodpovedný maklér alebo administrátor.' using errcode = '42501'; end if;
  if jsonb_typeof(coalesce(p, 'null')) <> 'object' then raise exception 'Chýbajú údaje majiteľa.'; end if;
  v_k := nullif(left(trim(coalesce(p->>'majitel_krstne', '')), 100), '');
  v_p := nullif(left(trim(coalesce(p->>'majitel_priezvisko', '')), 100), '');
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
           'meno', nullif(left(trim(coalesce(x->>'meno', '')), 150), ''),
           'telefon', nullif(left(trim(coalesce(x->>'telefon', '')), 60), ''),
           'email', nullif(left(trim(coalesce(x->>'email', '')), 160), ''),
           'podiel', nullif(left(trim(coalesce(x->>'podiel', '')), 30), ''))) order by o), '[]')
    into v_sv
    from jsonb_array_elements(case when jsonb_typeof(p->'spoluvlastnici') = 'array' then p->'spoluvlastnici' else '[]'::jsonb end) with ordinality as t(x, o)
   where jsonb_typeof(x) = 'object' and (coalesce(trim(x->>'meno'), '') <> '' or coalesce(trim(x->>'telefon'), '') <> '');
  if jsonb_array_length(v_sv) > 10 then raise exception 'Najviac 10 spoluvlastníkov.'; end if;
  insert into nehnutelnosti_interne (nehnutelnost_id) values (p_id) on conflict do nothing;
  update nehnutelnosti_interne set
    majitel_krstne = v_k, majitel_priezvisko = v_p,
    majitel_meno = case when v_k is not null or v_p is not null then concat_ws(' ', v_k, v_p) else majitel_meno end,
    spoluvlastnici = v_sv,
    gdpr_suhlas = coalesce((p->>'gdpr_suhlas')::boolean, false),
    gdpr_datum = case when coalesce((p->>'gdpr_suhlas')::boolean, false) then coalesce(nullif(p->>'gdpr_datum', '')::date, current_date) end
  where nehnutelnost_id = p_id;
end $$;
revoke execute on function public.ulozit_majitela(bigint, jsonb) from public, anon;
grant execute on function public.ulozit_majitela(bigint, jsonb) to authenticated;
