-- Preberanie inzerátov v skeneri (30. 11. 2026): administrátor môže maklérovi preberanie vypnúť
-- alebo mu nastaviť, koľko inzerátov môže prevziať za týždeň (pondelok–nedeľa). Maklér počet vidí v skeneri.
--  • Platí pre každé prevzatie makléra – tlačidlo Prevziať aj zápis hovoru, SMS alebo e-mailu pri voľnom inzeráte.
--  • Ak administrátor presunie inzerát maklérovi (Presunúť), limit sa neuplatní – rozhoduje on.
--  • Administrátora sa vypnutie ani limit netýka.
--  • Do týždňa sa počíta každý iný inzerát raz (opätovné prevzatie toho istého inzerátu sa neráta dvakrát).

alter table public.makleri add column if not exists prevzatia_stop boolean not null default false;
alter table public.makleri add column if not exists prevzatia_limit integer;
do $$ begin
  alter table public.makleri add constraint makleri_prevzatia_limit_rozsah check (prevzatia_limit is null or prevzatia_limit between 0 and 500);
exception when duplicate_object then null; end $$;

-- začiatok tohto týždňa (pondelok 0:00 slovenského času)
create or replace function public._zaciatok_tyzdna()
returns timestamptz language sql stable set search_path = public as $$
  select (date_trunc('week', now() at time zone 'Europe/Bratislava')) at time zone 'Europe/Bratislava'
$$;

-- koľko rôznych inzerátov maklér prevzal od pondelka
create or replace function public._prevzatia_tyzden(p_makler uuid)
returns integer language sql stable security definer set search_path = public as $$
  select count(distinct inzerat_id)::int from aktivity
  where makler_id = p_makler and typ = 'prevzatie' and vytvorene >= _zaciatok_tyzdna()
$$;
revoke all on function public._prevzatia_tyzden(uuid) from public, anon, authenticated;

-- moje preberanie: vypnuté, limit a počet tento týždeň (skener ho ukazuje maklérovi)
create or replace function public.moje_prevzatia()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare m record;
begin
  perform _over_aktivny();
  select rola, prevzatia_stop, prevzatia_limit into m from makleri where id = auth.uid();
  return jsonb_build_object(
    'stop', m.rola <> 'admin' and m.prevzatia_stop,
    'limit', case when m.rola = 'admin' then null else m.prevzatia_limit end,
    'pocet', _prevzatia_tyzden(auth.uid()),
    'od', _zaciatok_tyzdna());
end $$;
revoke all on function public.moje_prevzatia() from public, anon;
grant execute on function public.moje_prevzatia() to authenticated;

-- administrátor: koľko kto z jeho kancelárie prevzal tento týždeň
create or replace function public.prevzatia_tyzden_maklerov()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform _over_admin();
  return coalesce((select jsonb_object_agg(id, _prevzatia_tyzden(id)) from makleri where kancelaria_id is not distinct from aktivna_kancelaria()), '{}'::jsonb);
end $$;
revoke all on function public.prevzatia_tyzden_maklerov() from public, anon;
grant execute on function public.prevzatia_tyzden_maklerov() to authenticated;

-- administrátor nastaví maklérovi vypnutie a limit (prázdny limit = bez obmedzenia)
create or replace function public.nastavit_prevzatia_maklera(p_id uuid, p_stop boolean, p_limit integer)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform _over_admin();
  if not exists (select 1 from makleri where id = p_id and kancelaria_id is not distinct from aktivna_kancelaria()) then
    raise exception 'Maklér neexistuje.';
  end if;
  if p_limit is not null and (p_limit < 0 or p_limit > 500) then raise exception 'Limit zadajte od 0 do 500 inzerátov za týždeň.'; end if;
  update makleri set prevzatia_stop = coalesce(p_stop, false), prevzatia_limit = p_limit where id = p_id;
end $$;
revoke all on function public.nastavit_prevzatia_maklera(uuid, boolean, integer) from public, anon;
grant execute on function public.nastavit_prevzatia_maklera(uuid, boolean, integer) to authenticated;

-- prevzatie: kontrola vypnutia a týždenného limitu (inak bez zmeny)
create or replace function public.prevziat(p_inzerat text)
returns void language plpgsql security definer set search_path = public as $$
declare v_majitel uuid; k bigint := aktivna_kancelaria(); v_ja record; v_pocet int;
begin
  perform _over_aktivny();
  if not exists (select 1 from inzeraty where id = p_inzerat and okres = any(moje_okresy())) then
    raise exception 'Inzerát neexistuje.';
  end if;
  insert into prevzatia (inzerat_id, kancelaria_id) values (p_inzerat, k) on conflict do nothing;
  select makler_id into v_majitel from prevzatia where inzerat_id = p_inzerat and kancelaria_id = k for update;
  if v_majitel is not null and v_majitel <> auth.uid() then
    raise exception 'Inzerát už má prevzatý %.', _meno(v_majitel);
  end if;
  if v_majitel is null then
    -- riadok makléra sa zamkne, aby dve súčasné prevzatia neprešli cez limit
    select rola, prevzatia_stop, prevzatia_limit into v_ja from makleri where id = auth.uid() for update;
    if v_ja.rola <> 'admin' then
      if v_ja.prevzatia_stop then
        raise exception 'Preberanie inzerátov vám vypol administrátor. Inzeráty vidíte, ale prevziať ich nemôžete.';
      end if;
      if v_ja.prevzatia_limit is not null then
        v_pocet := _prevzatia_tyzden(auth.uid());
        if v_pocet >= v_ja.prevzatia_limit
           and not exists (select 1 from aktivity where makler_id = auth.uid() and typ = 'prevzatie' and inzerat_id = p_inzerat and vytvorene >= _zaciatok_tyzdna()) then
          raise exception 'Tento týždeň ste už prevzali % z % inzerátov (limit nastavil administrátor). Ďalšie môžete prevziať od pondelka.', v_pocet, v_ja.prevzatia_limit;
        end if;
      end if;
    end if;
    update prevzatia set makler_id = auth.uid(), prevzate = now(), upravene = now() where inzerat_id = p_inzerat and kancelaria_id = k;
    insert into aktivity (inzerat_id, makler_id, typ, kancelaria_id) values (p_inzerat, auth.uid(), 'prevzatie', k);
  end if;
end $$;
