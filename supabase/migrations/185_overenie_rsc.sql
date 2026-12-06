-- =====================================================================
-- 185: Titul RSc. pri overenom maklérovi
--  * v rozbalenej pečati: „Titul RSc. – najvyšší kariérny titul v realitách na Slovensku“
--    (namiesto „absolvoval program a skúšky…“, ktoré nesedelo pri maklérkach)
--  * portal_makleri(): overený maklér s overeným RSc. (údaj RSc. + splnený bod Ďalšie školenia)
--    má titul pri mene aj vtedy, keď ho nemá v profile; „RSc“ bez bodky sa opraví na „RSc.“
--  Inak bez zmeny oproti 182 / 184.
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
    v := v || jsonb_build_array(jsonb_build_object('t', 'Titul RSc.', 'd', 'najvyšší kariérny titul v realitách na Slovensku'));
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

create or replace function public.portal_makleri()
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with pv as (
    select p.makler_id, p.foto, p.telefon, p.email, p.web,
      coalesce(p.udaje->>'rsc', '') = 'true' and p.kontroly->'skolenia'->>'s' = 'ok' as rsc,
      nullif(left(regexp_replace(btrim(coalesce(p.oblast, '')), '\s+', ' ', 'g'), 80), '') as oblast,
      case when p.kontroly->'prax'->>'s' = 'ok' and (p.udaje->>'prax_od') ~ '^\d{4}$'
           then nullif(greatest(extract(year from current_date)::int - (p.udaje->>'prax_od')::int, 0), 0) end as roky
    from preverenia p
    where p.druh = 'makler' and p.makler_id is not null and _preverenie_na_portali(p)
  ), m as (
    select mk.*, w.adresa, w.domena, w.domena_pripojena, w.zverejnene as web,
      (select count(*) from nehnutelnosti n where n.makler_id = mk.id and _portal_viditelna(n)) as ponuk,
      coalesce((select k.slug from kancelarie k where k.id = mk.kancelaria_id), 'alpha') as kanc,
      pv.makler_id is not null as overeny, pv.foto as pv_foto, pv.telefon as pv_telefon, pv.email as pv_email,
      pv.web as pv_web, pv.oblast as pv_oblast, pv.roky as pv_roky, coalesce(pv.rsc, false) as pv_rsc
    from makleri mk
    left join weby w on w.makler_id = mk.id and not w.kancelaria and w.zverejnene is not null
    left join pv on pv.makler_id = mk.id
    where mk.aktivny
  )
  select jsonb_build_object(
    'makleri', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'id', m.id,
        -- titul RSc. vždy s bodkou a na konci; overený maklér s overeným RSc. ho má pri mene aj bez titulu v profile
        'meno', case when m.pv_rsc or coalesce(m.titul_za, '') ~* '(^|[[:space:],])RSc\.?($|[[:space:],])'
                     then concat_ws(', ', _meno_cele(m.titul_pred, m.meno,
                            nullif(btrim(regexp_replace(coalesce(m.titul_za, ''), '(^|[[:space:],]+)RSc\.?(?=$|[[:space:],])', '', 'gi'), ' ,'), '')), 'RSc.')
                     else _meno_cele(m.titul_pred, m.meno, m.titul_za) end,
        'telefon', coalesce(nullif(btrim(m.telefon), ''), nullif(btrim(m.pv_telefon), '')),
        'email', coalesce(nullif(btrim(m.email), ''), nullif(btrim(m.pv_email), '')),
        'foto', coalesce(case when m.pv_foto ~ '^https://' then m.pv_foto end,
                         case when m.foto like 'data:image/%' then m.foto end,
                         case when m.web->>'photo' ~ '^https://' then m.web->>'photo' end),
        'kancelaria', m.kanc, 'ponuk', m.ponuk,
        'oblast', coalesce(nullif(left(btrim(coalesce(m.web->>'area', '')), 80), ''), m.pv_oblast),
        'roky', coalesce(case when (m.web->>'years') ~ '^\d{1,2}$' then (m.web->>'years')::int end, m.pv_roky),
        'web', case when m.web is not null then
                 case when m.domena is not null and m.domena_pripojena is not null then 'https://' || m.domena || '/'
                      else 'https://app.realitnytypek.sk/stranka.html?m=' || m.adresa end
               when m.pv_web ~ '^https?://[^[:space:]"''<>]+$' then m.pv_web end))
      order by m.poradie nulls last, m.ponuk desc, m.meno) from m where m.ponuk > 0 or m.web is not null or m.overeny), '[]'::jsonb),
    'kancelarie', coalesce((select jsonb_object_agg(k, _portal_kancelaria(k)) from (select distinct kanc k from m where m.ponuk > 0 or m.web is not null or m.overeny) x), '{}'::jsonb))
$function$;
revoke execute on function public.portal_makleri() from public;
grant execute on function public.portal_makleri() to anon, authenticated;
