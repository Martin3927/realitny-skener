-- =====================================================================
-- 171: Prebiehajúce obchody – číslo konania o vklade a stav na katastri
--  * pri kroku „Podaný návrh na vklad“ sa zapíše číslo konania (V 1234/2026) a pracovisko (okresný úrad, katastrálny odbor)
--  * stav konania: v konaní / prerušené / vklad povolený / zamietnutý / zastavený – maklér ho zistí na katastri
--    (Sledovanie konania) a zapíše jedným ťuknutím; „vklad povolený“ odklikne krok „Rozhodnutie katastra“
--  * pri prerušenom, povolenom, zamietnutom aj zastavenom konaní sa lehota katastra nepripomína
--  * automatické čítanie stavu z katastra zatiaľ nie je (najprv treba overiť službu katastra)
-- =====================================================================
alter table public.obchody add column if not exists vklad_cislo text;
alter table public.obchody add column if not exists vklad_pracovisko text;
alter table public.obchody add column if not exists vklad_stav text;
alter table public.obchody add column if not exists vklad_stav_kedy date;
alter table public.obchody drop constraint if exists obchody_vklad_cislo_tvar;
alter table public.obchody add constraint obchody_vklad_cislo_tvar check (vklad_cislo is null or vklad_cislo ~ '^[VZP] \d{1,7}/\d{4}$');
alter table public.obchody drop constraint if exists obchody_vklad_pracovisko_dlzka;
alter table public.obchody add constraint obchody_vklad_pracovisko_dlzka check (vklad_pracovisko is null or length(vklad_pracovisko) <= 80);
alter table public.obchody drop constraint if exists obchody_vklad_stav_hodnota;
alter table public.obchody add constraint obchody_vklad_stav_hodnota check (vklad_stav is null or vklad_stav in ('konanie', 'prerusene', 'povolene', 'zamietnute', 'zastavene'));

-- číslo konania v jednotnom tvare: „v-1234/26“, „V1234 / 2026“ → „V 1234/2026“
create or replace function public._cislo_konania(p text) returns text
language sql immutable as $$
  select case when m is null then null
    else upper(m[1]) || ' ' || ltrim(m[2], '0') || '/' || case when length(m[3]) = 2 then '20' || m[3] else m[3] end end
  from (select regexp_match(coalesce(p, ''), '^\s*([VZPvzp])\s*[-–.\s]?\s*0*(\d{1,7})\s*/\s*(\d{4}|\d{2})\s*$') as m) x
$$;

-- lehota katastra sa pri prerušenom alebo skončenom konaní nepočíta
create or replace function public._obchod_lehota(o obchody) returns date
language sql immutable as $$
  select case when o.vklad_stav in ('prerusene', 'povolene', 'zamietnute', 'zastavene') then null
              when o.kroky ? 'vklad' and o.kroky->>'vklad' ~ '^\d{4}-\d{2}-\d{2}$'
              then (o.kroky->>'vklad')::date + case when o.vklad_rychly then 20 else 30 end end
$$;

-- p: {cislo, pracovisko, stav}; stav „povolene“ odklikne krok „Rozhodnutie katastra“
create or replace function public.obchod_konanie(p_id bigint, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o obchody; v_cislo text; v_stav text;
begin
  perform _over_aktivny();
  select * into o from obchody where id = p_id for update;
  if not found or o.kancelaria_id <> aktivna_kancelaria() or not smie_obchody() then raise exception 'Obchod sa nenašiel.'; end if;
  if not (ja_admin() or o.makler_id = auth.uid()) then raise exception 'Upraviť môže maklér obchodu alebo administrátor.' using errcode = '42501'; end if;
  if o.stav in ('dokonceny', 'zruseny') then raise exception 'Obchod je už uzavretý.'; end if;
  if o.transakcia = 'prenajom' then raise exception 'Pri prenájme sa kataster nepoužíva.'; end if;
  if jsonb_typeof(coalesce(p, 'null')) <> 'object' then raise exception 'Chýbajú údaje.'; end if;
  if not (o.kroky ? 'vklad') then raise exception 'Najprv odklikni „Podaný návrh na vklad“.'; end if;
  if p ? 'cislo' and nullif(trim(coalesce(p->>'cislo', '')), '') is not null then
    v_cislo := _cislo_konania(p->>'cislo');
    if v_cislo is null then raise exception 'Číslo konania napíš v tvare V 1234/2026 (nájdeš ho na potvrdení o podaní návrhu).'; end if;
  end if;
  v_stav := nullif(p->>'stav', '');
  if v_stav is not null and v_stav not in ('konanie', 'prerusene', 'povolene', 'zamietnute', 'zastavene') then raise exception 'Neznámy stav konania.'; end if;
  update obchody set
    vklad_cislo = case when p ? 'cislo' then v_cislo else vklad_cislo end,
    vklad_pracovisko = case when p ? 'pracovisko' then nullif(left(trim(coalesce(p->>'pracovisko', '')), 80), '') else vklad_pracovisko end,
    vklad_stav = case when p ? 'stav' then v_stav else vklad_stav end,
    vklad_stav_kedy = case when p ? 'stav' and v_stav is distinct from vklad_stav then current_date when p ? 'stav' and v_stav is null then null else vklad_stav_kedy end,
    upravene = now()
  where id = p_id;
  if v_stav = 'povolene' and not (o.kroky ? 'kataster') then
    perform obchod_krok(p_id, 'kataster', true);
  end if;
  if v_stav in ('prerusene', 'povolene', 'zamietnute', 'zastavene') then
    update pripomienky set zrusena = now() where obchod_id = p_id and druh = 'obchod' and poznamka like '%lehota katastra%' and hotovo is null and zrusena is null;
  end if;
  return (select to_jsonb(x) from obchody x where x.id = p_id);
end $$;
revoke execute on function public.obchod_konanie(bigint, jsonb) from public, anon;
grant execute on function public.obchod_konanie(bigint, jsonb) to authenticated;
