-- =====================================================================
-- 182: Overený maklér – oprávnenie na viazanú živnosť v rozbalenej pečati (prvá výhoda)
--  udaje.opravnenie_druh (odklik v Správe zákazníkov):
--   zivnost    → „má oprávnenie na viazanú živnosť: Sprostredkovanie predaja, prenájmu a kúpy nehnuteľností (realitná činnosť)“
--   kancelaria → „viazanú živnosť vykonáva na základe zmluvy s realitnou kanceláriou“
--   sro        → spoločnosť s oprávnením na realitnú činnosť v obchodnom registri
--  ukáže sa len pri bode kontroly Oprávnenie označenom ako splnený. Inak bez zmeny oproti 181.
-- =====================================================================
create or replace function public._preverenie_verejne(p public.preverenia)
 returns jsonb language plpgsql stable set search_path = public as $$
declare
  k jsonb := coalesce(p.kontroly, '{}'::jsonb);
  u jsonb := coalesce(p.udaje, '{}'::jsonb);
  kanc boolean := p.druh = 'kancelaria';
  v jsonb := '[]'::jsonb;
  o text[] := '{}';
  n bigint; h numeric; t text;
  b record;
  sl text[] := '{}';
  adr text;
begin
  -- oprávnenie na realitnú činnosť (viazaná živnosť) – len pri overenom bode Oprávnenie
  if k->'opravnenie'->>'s' = 'ok' and coalesce(u->>'opravnenie_druh', '') in ('zivnost', 'kancelaria', 'sro') then
    v := v || jsonb_build_array(jsonb_build_object('t', 'Oprávnenie na realitnú činnosť', 'd', case u->>'opravnenie_druh'
      when 'zivnost' then 'má oprávnenie na viazanú živnosť: Sprostredkovanie predaja, prenájmu a kúpy nehnuteľností (realitná činnosť)'
      when 'kancelaria' then 'viazanú živnosť vykonáva na základe zmluvy s realitnou kanceláriou'
      else 'spoločnosť s oprávnením na realitnú činnosť, zapísaná v obchodnom registri' end));
  end if;
  -- RSc. (len maklér, bod Ďalšie školenia overený)
  if not kanc and coalesce(u->>'rsc', '') = 'true' and k->'skolenia'->>'s' = 'ok' then
    v := v || jsonb_build_array(jsonb_build_object('t', 'Titul RSc.', 'd', 'absolvoval program a skúšky na titul RSc.'));
  end if;
  -- prax
  if coalesce(u->>'prax_od', '') ~ '^\d{4}$' and k->'prax'->>'s' = 'ok' then
    n := extract(year from current_date)::int - (u->>'prax_od')::int;
    if n >= 1 then
      v := v || jsonb_build_array(jsonb_build_object('t', _pv_sklon(n, 'rok', 'roky', 'rokov') || case when kanc then ' na trhu' else ' v realitách' end,
                                                     'd', 'od roku ' || (u->>'prax_od')));
    end if;
  end if;
  -- uzavreté obchody
  if coalesce(u->>'obchody_12m', '') ~ '^\d{1,5}$' and k->'obchody'->>'s' = 'ok' and (u->>'obchody_12m')::int > 0 then
    v := v || jsonb_build_array(jsonb_build_object('t', _pv_sklon((u->>'obchody_12m')::int, 'uzavretý obchod', 'uzavreté obchody', 'uzavretých obchodov') || ' za posledný rok',
                                                   'd', 'overené podľa zmlúv'));
  end if;
  -- recenzie Google
  if coalesce(u->>'google_hodnotenie', '') ~ '^\d(\.\d)?$' and k->'recenzie'->>'s' = 'ok' then
    h := (u->>'google_hodnotenie')::numeric;
    if h between 1 and 5 then
      v := v || jsonb_build_array(jsonb_build_object('t', 'Hodnotenie ' || replace(to_char(h, 'FM0.0'), '.', ',') || ' na Googli',
        'd', case when coalesce(u->>'google_pocet', '') ~ '^\d{1,6}$' then _pv_sklon((u->>'google_pocet')::int, 'recenzia', 'recenzie', 'recenzií') else 'overené recenzie' end));
    end if;
  end if;
  -- členstvo v asociácii
  if k->'clenstvo'->>'s' = 'ok' and (coalesce(u->>'narks', '') = 'true' or coalesce(u->>'rusr', '') = 'true') then
    t := case when coalesce(u->>'narks', '') = 'true' and coalesce(u->>'rusr', '') = 'true' then 'Člen NARKS a Realitnej únie SR'
              when coalesce(u->>'narks', '') = 'true' then 'Člen NARKS' else 'Člen Realitnej únie SR' end;
    v := v || jsonb_build_array(jsonb_build_object('t', t, 'd', 'dodržiava etický kódex asociácie'));
  end if;
  if k->'zalohy'->>'s' = 'ok' then
    v := v || jsonb_build_array(jsonb_build_object('t', 'Zálohy v bezpečí', 'd', 'len cez úschovu u notára, v banke alebo na vyhradenom účte'));
  end if;
  if k->'goaml'->>'s' = 'ok' then
    v := v || jsonb_build_array(jsonb_build_object('t', 'Plní povinnosti proti praniu špinavých peňazí',
      'd', 'registrácia v goAML' || case when k->'aml_skolenie'->>'s' = 'ok' then ' a školenie AML' else '' end));
  end if;
  if k->'dopyt'->>'s' = 'ok' then
    v := v || jsonb_build_array(jsonb_build_object('t', 'Rýchla odpoveď', 'd', 'na dopyt odpovedá do 24 hodín'));
  end if;
  if coalesce(u->>'fb_hodnotenie', '') ~ '^\d(\.\d)?$' and k->'facebook'->>'s' = 'ok' then
    h := (u->>'fb_hodnotenie')::numeric;
    if h between 1 and 5 then
      v := v || jsonb_build_array(jsonb_build_object('t', 'Hodnotenie ' || replace(to_char(h, 'FM0.0'), '.', ',') || ' na Facebooku',
        'd', case when coalesce(u->>'fb_pocet', '') ~ '^\d{1,6}$' then _pv_sklon((u->>'fb_pocet')::int, 'recenzia', 'recenzie', 'recenzií') else 'overené recenzie' end));
    end if;
  end if;
  -- čo všetko sme overili (body označené ako splnené, v pevnom poradí)
  for b in select * from (values
      (1, 'totoznost', 'osobný videohovor'), (2, 'opravnenie', 'oprávnenie na realitnú činnosť'), (3, 'kancelaria', 'potvrdenie od kancelárie'),
      (4, 'prax', 'prax'), (5, 'obchody', 'uzavreté obchody'), (7, 'recenzie', 'recenzie'),
      (8, 'zmluvy', 'zmluvy a províziu'), (9, 'zalohy', 'zálohy'), (11, 'goaml', 'goAML'),
      (12, 'aml_skolenie', 'školenie AML'), (13, 'inzeraty', 'pravdivosť inzerátov'), (14, 'dopyt', 'odpoveď na dopyt'),
      (15, 'skolenia', 'školenia'), (16, 'clenstvo', 'členstvo v asociácii'), (17, 'facebook', 'recenzie na Facebooku')) x(poradie, kluc, nazov)
    order by poradie
  loop
    if k->b.kluc->>'s' = 'ok' then o := o || b.nazov; end if;
  end loop;
  -- čo zabezpečí: vybrané služby + vlastné (jedna na riadok alebo oddelené čiarkou), bez duplicít, najviac 24
  if jsonb_typeof(u->'sluzby') = 'array' then
    select coalesce(array_agg(z.x order by z.poradie), '{}') into sl
    from (select left(btrim(e), 80) x, min(i) poradie from jsonb_array_elements_text(u->'sluzby') with ordinality s(e, i)
          where btrim(e) <> '' group by left(btrim(e), 80)) z;
  end if;
  if btrim(coalesce(u->>'sluzby_ine', '')) <> '' then
    select sl || coalesce(array_agg(z.x order by z.poradie), '{}') into sl
    from (select left(btrim(e), 80) x, min(i) poradie from regexp_split_to_table(u->>'sluzby_ine', E'[\n,;]+') with ordinality s(e, i)
          where btrim(e) <> '' and not (left(btrim(e), 80) = any (sl)) group by left(btrim(e), 80)) z;
  end if;
  sl := sl[1:24];
  -- kancelária: bez kamennej kancelárie, vlastná adresa, alebo adresa preverenej kancelárie, pod ktorou maklér je
  if coalesce(u->>'bez_kancelarie', '') <> 'true' then
    adr := nullif(btrim(coalesce(case when kanc then p.adresa else u->>'adresa_kancelarie' end, '')), '');
    if adr is null and not kanc and p.nadradena_id is not null then
      select nullif(btrim(coalesce(x.adresa, '')), '') into adr from preverenia x where x.id = p.nadradena_id;
    end if;
  end if;
  return jsonb_build_object(
    'sluzby', to_jsonb(sl),
    'kancelaria', case when coalesce(u->>'bez_kancelarie', '') = 'true' then jsonb_build_object('bez', true)
                       when adr is not null then jsonb_build_object('adresa', left(adr, 300)) end,
    'do', p.platne_do,
    'od', coalesce(p.schvalene::date, p.platne_od),
    'text', nullif(left(btrim(coalesce(u->>'odporucanie', '')), 300), ''),
    'vyhody', v,
    'overene', to_jsonb(o));
end $$;
revoke all on function public._preverenie_verejne(public.preverenia) from public, anon, authenticated;
