-- =====================================================================
-- 158: Prebiehajúce obchody – termíny do kalendára, lehota katastra, krok AML
--  * termín podpisu kúpnej zmluvy a odovzdania nehnuteľnosti → udalosť v kalendári makléra obchodu
--    (pripomenie sa ako každá udalosť: deň vopred o 18:00 a ráno); obchody.terminy = {krok: {cas, miesto, udalost_id}}
--  * lehota katastra: od dátumu podania návrhu na vklad 30 dní, pri autorizovanej zmluve a elektronickom návrhu 20 dní
--    (obchody.vklad_rychly); keď rozhodnutie nie je odkliknuté, pripomenie sa v deň uplynutia a 3, 7, 14 dní po ňom
--  * nový krok „aml“ – AML overenie predávajúceho a kupujúceho
-- =====================================================================
alter table public.obchody add column if not exists terminy jsonb not null default '{}';
alter table public.obchody add column if not exists vklad_rychly boolean not null default false;
alter table public.obchody drop constraint if exists obchody_terminy_objekt;
alter table public.obchody add constraint obchody_terminy_objekt check (jsonb_typeof(terminy) = 'object' and length(terminy::text) <= 2000);

-- odkliky – pribudol krok AML (inak rovnako ako v 157)
create or replace function public.obchod_krok(p_id bigint, p_krok text, p_hotovo boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o obchody; v_k jsonb; v_min text;
  v_poradie text[] := array['dohoda', 'rezervacia', 'financovanie', 'zmluvy', 'kataster', 'odovzdanie'];
begin
  perform _over_aktivny();
  if p_krok is null or p_krok not in ('aml', 'navrh_kz', 'podpis_kz', 'kupna_cena', 'vklad', 'kataster', 'odovzdanie', 'recenzia') then raise exception 'Neznámy krok.'; end if;
  select * into o from obchody where id = p_id for update;
  if not found or o.kancelaria_id <> aktivna_kancelaria() or not smie_obchody() then raise exception 'Obchod sa nenašiel.'; end if;
  if not (ja_admin() or o.makler_id = auth.uid()) then raise exception 'Kroky odkliká maklér obchodu alebo administrátor.' using errcode = '42501'; end if;
  if o.stav in ('dokonceny', 'zruseny') then raise exception 'Obchod je už uzavretý – kroky sa nedajú meniť.'; end if;
  if o.transakcia = 'prenajom' and p_krok in ('vklad', 'kataster') then raise exception 'Pri prenájme sa tento krok nepoužíva.'; end if;

  v_k := case when coalesce(p_hotovo, false)
              then o.kroky || jsonb_build_object(p_krok, coalesce(o.kroky->>p_krok, to_char(now() at time zone 'Europe/Bratislava', 'YYYY-MM-DD')))
              else o.kroky - p_krok end;
  update obchody set kroky = v_k, upravene = now() where id = p_id;

  if coalesce(p_hotovo, false) then
    v_min := case
      when v_k ? 'odovzdanie' and (o.transakcia = 'prenajom' or v_k ? 'kataster') then 'odovzdanie'
      when v_k ?| array['vklad', 'kataster'] then 'kataster'
      when v_k ?| array['navrh_kz', 'podpis_kz', 'kupna_cena'] then 'zmluvy' end;
    if v_min is not null and array_position(v_poradie, v_min) > coalesce(array_position(v_poradie, o.stav), 0) then
      perform ulozit_obchod(jsonb_build_object('id', p_id, 'stav', v_min));
    end if;
  end if;
  return (select to_jsonb(x) from obchody x where x.id = p_id);
end $$;
revoke execute on function public.obchod_krok(bigint, text, boolean) from public, anon;
grant execute on function public.obchod_krok(bigint, text, boolean) to authenticated;

-- ---------------------------------------------------------------- návrh na vklad: dátum podania a lehota
create or replace function public.obchod_vklad(p_id bigint, p_datum date, p_rychly boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o obchody;
begin
  perform _over_aktivny();
  select * into o from obchody where id = p_id for update;
  if not found or o.kancelaria_id <> aktivna_kancelaria() or not smie_obchody() then raise exception 'Obchod sa nenašiel.'; end if;
  if not (ja_admin() or o.makler_id = auth.uid()) then raise exception 'Upraviť môže maklér obchodu alebo administrátor.' using errcode = '42501'; end if;
  if o.stav in ('dokonceny', 'zruseny') then raise exception 'Obchod je už uzavretý.'; end if;
  if not (o.kroky ? 'vklad') then raise exception 'Najprv odklikni „Podaný návrh na vklad“.'; end if;
  if p_datum is not null and (p_datum > current_date + 1 or p_datum < current_date - 365) then raise exception 'Skontroluj dátum podania návrhu.'; end if;
  update obchody set
    kroky = case when p_datum is null then kroky else kroky || jsonb_build_object('vklad', to_char(p_datum, 'YYYY-MM-DD')) end,
    vklad_rychly = coalesce(p_rychly, vklad_rychly),
    upravene = now()
  where id = p_id;
  -- pripomienky lehoty sa počítajú znova od nového dátumu
  update pripomienky set zrusena = now() where obchod_id = p_id and druh = 'obchod' and poznamka like '%lehota katastra%' and hotovo is null and zrusena is null;
  return (select to_jsonb(x) from obchody x where x.id = p_id);
end $$;
revoke execute on function public.obchod_vklad(bigint, date, boolean) from public, anon;
grant execute on function public.obchod_vklad(bigint, date, boolean) to authenticated;

-- dátum, do ktorého má kataster rozhodnúť (null = návrh nie je podaný)
create or replace function public._obchod_lehota(o obchody) returns date
language sql immutable as $$
  select case when o.kroky ? 'vklad' and o.kroky->>'vklad' ~ '^\d{4}-\d{2}-\d{2}$'
              then (o.kroky->>'vklad')::date + case when o.vklad_rychly then 20 else 30 end end
$$;

-- ---------------------------------------------------------------- termíny do kalendára
create or replace function public.obchod_termin(p_id bigint, p_krok text, p_cas timestamptz, p_miesto text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o obchody; v_uid bigint; v_kto uuid; v_nazov text; v_pozn text; v_uc uuid[] := '{}'; v_t jsonb;
begin
  perform _over_aktivny();
  if p_krok is null or p_krok not in ('podpis_kz', 'odovzdanie') then raise exception 'Termín sa dá zadať pri podpise zmluvy a odovzdaní.'; end if;
  select * into o from obchody where id = p_id for update;
  if not found or o.kancelaria_id <> aktivna_kancelaria() or not smie_obchody() then raise exception 'Obchod sa nenašiel.'; end if;
  if not (ja_admin() or o.makler_id = auth.uid()) then raise exception 'Termín zadá maklér obchodu alebo administrátor.' using errcode = '42501'; end if;
  if o.stav in ('dokonceny', 'zruseny') then raise exception 'Obchod je už uzavretý.'; end if;
  if p_cas is not null and p_cas < now() - interval '1 day' then raise exception 'Termín je v minulosti.'; end if;

  v_uid := nullif(o.terminy->p_krok->>'udalost_id', '')::bigint;
  if p_cas is null then
    if v_uid is not null then
      update udalosti set zrusene = now() where id = v_uid and zrusene is null;
      update pripomienky set zrusena = now() where udalost_id = v_uid and hotovo is null and zrusena is null;
    end if;
    update obchody set terminy = terminy - p_krok, upravene = now() where id = p_id;
    return (select to_jsonb(x) from obchody x where x.id = p_id);
  end if;

  -- udalosť patrí maklérovi obchodu; keď termín zadá administrátor, je na nej ako účastník
  v_kto := coalesce((select id from makleri where id = o.makler_id and aktivny), auth.uid());
  if auth.uid() is distinct from v_kto then v_uc := array[auth.uid()]; end if;
  v_nazov := left(case when p_krok = 'podpis_kz'
                       then '✍️ Podpis ' || case when o.transakcia = 'prenajom' then 'nájomnej' else 'kúpnej' end || ' zmluvy – '
                       else '🔑 Odovzdanie nehnuteľnosti – ' end || o.nazov, 140);
  v_pozn := nullif(concat_ws(' · ', 'Prebiehajúci obchod', 'predávajúci ' || o.predavajuci_meno, 'kupujúci ' || o.kupujuci_meno), 'Prebiehajúci obchod');
  if v_uid is not null and exists (select 1 from udalosti where id = v_uid and zrusene is null) then
    update udalosti set nazov = v_nazov, zaciatok = p_cas, koniec = p_cas + interval '1 hour', cely_den = false,
      miesto = nullif(left(trim(coalesce(p_miesto, '')), 200), ''), poznamka = v_pozn, nehnutelnost_id = o.nehnutelnost_id
    where id = v_uid;
  else
    insert into udalosti (makler_id, nazov, zaciatok, koniec, typ, miesto, poznamka, nehnutelnost_id, ucastnici, kancelaria_id)
    values (v_kto, v_nazov, p_cas, p_cas + interval '1 hour', case when p_krok = 'podpis_kz' then 'podpis' else 'stretnutie' end,
            nullif(left(trim(coalesce(p_miesto, '')), 200), ''), v_pozn, o.nehnutelnost_id, v_uc, o.kancelaria_id)
    returning id into v_uid;
  end if;
  perform _upozornenia_udalosti(v_uid);
  v_t := jsonb_build_object('cas', p_cas, 'miesto', nullif(left(trim(coalesce(p_miesto, '')), 200), ''), 'udalost_id', v_uid);
  update obchody set terminy = terminy || jsonb_build_object(p_krok, jsonb_strip_nulls(v_t)), upravene = now() where id = p_id;
  return (select to_jsonb(x) from obchody x where x.id = p_id);
end $$;
revoke execute on function public.obchod_termin(bigint, text, timestamptz, text) from public, anon;
grant execute on function public.obchod_termin(bigint, text, timestamptz, text) to authenticated;

-- ukončený obchod zruší svoje budúce termíny v kalendári
create or replace function public._obchod_terminy_zrus() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_uid bigint;
begin
  if new.stav = 'zruseny' and old.stav is distinct from 'zruseny' then
    for v_uid in select (v->>'udalost_id')::bigint from jsonb_each(new.terminy) as t(k, v) where v ? 'udalost_id' loop
      update udalosti set zrusene = now() where id = v_uid and zrusene is null and zaciatok > now();
      update pripomienky set zrusena = now() where udalost_id = v_uid and hotovo is null and zrusena is null and cas > now();
    end loop;
  end if;
  return new;
exception when others then return new;
end $$;
revoke execute on function public._obchod_terminy_zrus() from public, anon, authenticated;
drop trigger if exists obchod_terminy_zrus on public.obchody;
create trigger obchod_terminy_zrus after update of stav on public.obchody for each row execute function public._obchod_terminy_zrus();

-- ---------------------------------------------------------------- pripomienky: dohody + lehota katastra
create or replace function public.upozornit_na_obchody() returns integer
language plpgsql security definer set search_path = public as $$
declare r record; v_komu uuid; v_n int := 0; v_dni int; v_text text; v_co text;
begin
  for r in
    select o.id, o.makler_id, o.kancelaria_id, o.nazov, o.kupujuci_meno, o.predavajuci_meno, 'rezervacna' as co, o.rezervacna_do as koniec
      from obchody o
     where o.stav not in ('dokonceny', 'zruseny') and o.rezervacna_do is not null and (o.rezervacna_do - current_date) in (7, 3, 1, 0)
    union all
    select o.id, o.makler_id, o.kancelaria_id, o.nazov, o.kupujuci_meno, o.predavajuci_meno, 'sprostredkovanie', o.sprostredkovanie_do
      from obchody o
     where o.stav not in ('dokonceny', 'zruseny') and o.sprostredkovanie and o.sprostredkovanie_do is not null
       and (o.sprostredkovanie_do - current_date) in (14, 3, 0)
       and not exists (select 1 from nehnutelnosti_interne i join nehnutelnosti x on x.id = i.nehnutelnost_id
                        where i.nehnutelnost_id = o.nehnutelnost_id and i.zmluva and i.zmluva_do = o.sprostredkovanie_do
                          and x.stav in ('aktivne', 'rezervovane', 'neaktivne', 'koncept'))
    union all
    -- lehota katastra: v deň uplynutia a 3, 7, 14 dní po ňom, kým nie je rozhodnutie odkliknuté
    select o.id, o.makler_id, o.kancelaria_id, o.nazov, o.kupujuci_meno, o.predavajuci_meno, 'kataster', _obchod_lehota(o)
      from obchody o
     where o.stav not in ('dokonceny', 'zruseny') and o.transakcia = 'predaj' and o.kroky ? 'vklad' and not (o.kroky ? 'kataster')
       and (current_date - _obchod_lehota(o)) in (0, 3, 7, 14)
  loop
    v_dni := r.koniec - current_date;
    v_komu := coalesce((select id from makleri where id = r.makler_id and aktivny and (rola = 'admin' or 'obchody' = any(pristup))),
                       (select id from makleri where rola = 'admin' and aktivny and kancelaria_id = r.kancelaria_id order by vytvorene limit 1));
    if v_komu is null then continue; end if;
    if r.co = 'kataster' then
      v_text := case when v_dni = 0 then 'Dnes uplýva lehota katastra na rozhodnutie o vklade: '
                     else 'Uplynula lehota katastra (' || to_char(r.koniec, 'DD.MM.YYYY') || ', pred ' || _dni_text(-v_dni) || '): ' end ||
                left(r.nazov, 90) || '. Rozhodnutie o vklade ešte nie je odkliknuté – over stav konania na katastri.';
    else
      v_co := case when r.co = 'rezervacna' then 'rezervačná dohoda' else 'dohoda o sprostredkovaní' end;
      v_text := case when v_dni = 0 then 'Dnes končí ' || v_co || ': '
                     when v_dni = 1 then 'Zajtra končí ' || v_co || ': '
                     else upper(left(v_co, 1)) || substr(v_co, 2) || ' končí o ' || _dni_text(v_dni) || ' (' || to_char(r.koniec, 'DD.MM.YYYY') || '): ' end ||
                left(r.nazov, 90) ||
                case when r.co = 'rezervacna' then coalesce(' · kupujúci ' || r.kupujuci_meno, '') || '. Skontroluj financovanie a termín kúpnej zmluvy, prípadne dohodni predĺženie.'
                     else coalesce(' · predávajúci ' || r.predavajuci_meno, '') || '. Dohodni predĺženie.' end;
    end if;
    if exists (select 1 from pripomienky where obchod_id = r.id and druh = 'obchod' and vytvorene::date = current_date and poznamka = v_text) then continue; end if;
    insert into pripomienky (makler_id, obchod_id, cas, poznamka, druh, kancelaria_id)
    values (v_komu, r.id, now(), left(v_text, 500), 'obchod', r.kancelaria_id);
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;
revoke execute on function public.upozornit_na_obchody() from public, anon, authenticated;
