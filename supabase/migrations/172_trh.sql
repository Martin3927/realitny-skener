-- =====================================================================
-- 172: Trh – mesačný prehľad zo skenera a doba predaja
--  * trh_prehlad(okres, druh, izby): za posledných 12 mesiacov (od začiatku sledovania okresu) počet ponúk na trhu,
--    nové a zmiznuté, medián ceny za m², medián doby na trhu zmiznutých inzerátov a zlacnené inzeráty;
--    teraz: ponuky na trhu, podiel súkromných, medián €/m², ako dlho sú na trhu; byty aj podľa počtu izieb;
--    najdlhšie na trhu (súkromní predajcovia – dobré na oslovenie) a najviac zlacnené
--  * doba na trhu: od zverejnenia (dátum z portálu, inak kedy ho skener prvýkrát videl) do zmiznutia;
--    keď ten istý byt niekto zmazal a pridal znova (zhoda fotiek, migrácia 146), počíta sa od prvého inzerátu
--    (ak medzi nimi nebolo viac ako 60 dní)
--  * inzeráty, ktoré boli na portáli už pri prvom načítaní okresu a nemajú dátum z portálu, majú dobu „aspoň“
--    a do mediánov sa nerátajú
--  * zmiznutie z portálu nemusí znamenať predaj (predajca mohol inzerát stiahnuť) – aplikácia to píše
--  * pripomienka administrátorom 1. dňa v mesiaci o 9:00, že prehľad za minulý mesiac je pripravený (dá sa vypnúť)
-- =====================================================================

-- cena inzerátu platná v daný deň (z histórie cien; bez histórie aktuálna cena)
create or replace function public._cena_k_datumu(p_hist jsonb, p_cena integer, p_den date) returns numeric
language sql immutable as $$
  select coalesce((select (e->>1)::numeric from jsonb_array_elements(case when jsonb_typeof(p_hist) = 'array' then p_hist else '[]'::jsonb end) e
                   where jsonb_typeof(e) = 'array' and e->>0 ~ '^\d{4}-\d{2}-\d{2}' and e->>1 ~ '^\d+(\.\d+)?$' and (e->>0)::date <= p_den
                   order by (e->>0)::date desc limit 1), p_cena)
$$;

create or replace function public.trh_prehlad(p_okres text default null, p_typ text default 'byt', p_izby integer default null) returns jsonb
language plpgsql stable set search_path = public as $$
declare v_okresy text[]; v_okres text; v_start date; v_vysledok jsonb;
begin
  if not ja_aktivny() or not ma_pristup('inzeraty') then raise exception 'Prehľad trhu je pre maklérov so skenerom.' using errcode = '42501'; end if;
  v_okresy := moje_okresy();
  v_okres := coalesce(nullif(p_okres, ''), v_okresy[1]);
  if v_okres is null or not (v_okres = any(v_okresy)) then raise exception 'Tento okres skener pre tvoju kanceláriu nesleduje.'; end if;
  if coalesce(p_typ, '') not in ('byt', 'dom', 'pozemok', 'chata', 'garaz') then raise exception 'Neznámy druh nehnuteľnosti.'; end if;
  select min(prvy_krat)::date into v_start from inzeraty where okres = v_okres;
  if v_start is null then
    return jsonb_build_object('okres', v_okres, 'okresy', to_jsonb(v_okresy), 'typ', p_typ, 'izby', p_izby, 'od', null, 'mesiace', '[]'::jsonb, 'teraz', null);
  end if;

  with b as (
    select i.id, i.nazov, i.url, i.portal, i.cena, i.plocha, i.izby, i.obec, i.foto, i.aktivny, i.naposledy, i.prvy_krat, i.predajca_typ,
      i.historia_cien,
      least(coalesce(i.publikovane, i.prvy_krat::date), i.prvy_krat::date) as zac0,
      (i.publikovane is not null and i.publikovane < i.prvy_krat::date) or i.prvy_krat::date >= v_start + 3 as isty0
    from inzeraty i
    where i.okres = v_okres and i.typ = p_typ and i.duplikat_z is null
      and (p_izby is null or (p_izby >= 4 and i.izby >= 4) or i.izby = p_izby)
  ),
  -- ten istý byt zverejnený znova (najviac 60 dní po zmiznutí predošlého inzerátu): začiatok od prvého
  pr as (
    select b.id, min((z->>'od')::timestamptz::date) as od
    from b join inzeraty_predtym p on p.inzerat_id = b.id, jsonb_array_elements(p.zhody) z
    where (z->>'do')::timestamptz::date >= b.zac0 - 60
    group by b.id
  ),
  x as (
    select b.*, least(b.zac0, coalesce(pr.od, b.zac0)) as zac, b.isty0 or pr.od is not null as isty,
      pr.od is not null and pr.od < b.zac0 as znova,
      case when b.aktivny then current_date else b.naposledy::date end as kon,
      (case when b.aktivny then current_date else b.naposledy::date end) - least(b.zac0, coalesce(pr.od, b.zac0)) as dni
    from b left join pr on pr.id = b.id
  ),
  -- zmeny ceny: každý zápis z histórie s predošlou cenou
  h as (
    select x.id, (e.v->>0)::date as d, (e.v->>1)::numeric as c, lag((e.v->>1)::numeric) over (partition by x.id order by e.n) as pred
    from x, jsonb_array_elements(case when jsonb_typeof(x.historia_cien) = 'array' then x.historia_cien else '[]'::jsonb end) with ordinality e(v, n)
    where jsonb_typeof(e.v) = 'array' and e.v->>0 ~ '^\d{4}-\d{2}-\d{2}' and e.v->>1 ~ '^\d+(\.\d+)?$'
  ),
  zmena as (
    select x.id, count(*) filter (where h.c < h.pred) as zlacnel,
      (array_agg(h.c order by h.d))[1] as prva
    from x join h on h.id = x.id group by x.id
  ),
  m as (
    select g::date as od, least((g + interval '1 month' - interval '1 day')::date, current_date) as do_
    from generate_series(date_trunc('month', greatest(v_start::timestamp, (current_date - interval '11 months')::timestamp)), date_trunc('month', current_date::timestamp), interval '1 month') g
  ),
  mesiace as (
    select m.od, m.do_,
      m.od < v_start + 3 as neuplny,
      (select count(*) from x where x.zac <= m.do_ and (x.aktivny or x.naposledy::date > m.do_)) as na_trhu,
      (select count(*) from x where x.zac between m.od and m.do_ and x.isty) as nove,
      (select count(*) from x where not x.aktivny and x.naposledy::date between m.od and m.do_) as zmiznute,
      (select percentile_cont(0.5) within group (order by x.dni) from x where not x.aktivny and x.isty and x.naposledy::date between m.od and m.do_) as doba,
      (select count(*) from x where not x.aktivny and x.isty and x.naposledy::date between m.od and m.do_) as doba_n,
      (select percentile_cont(0.5) within group (order by _cena_k_datumu(x.historia_cien, x.cena, m.do_) / x.plocha)
         from x where x.plocha > 5 and x.zac <= m.do_ and (x.aktivny or x.naposledy::date > m.do_) and _cena_k_datumu(x.historia_cien, x.cena, m.do_) > 1000) as cena_m2,
      (select count(distinct h.id) from h where h.c < h.pred and h.d between m.od and m.do_) as zlacnene,
      (select avg((h.c / h.pred - 1) * 100) from h where h.c < h.pred and h.d between m.od and m.do_) as zlacnene_pct
    from m
  ),
  izby as (
    select case when x.izby >= 4 then 4 else x.izby end as izby,
      count(*) filter (where x.aktivny) as na_trhu,
      percentile_cont(0.5) within group (order by x.cena::numeric / x.plocha) filter (where x.aktivny and x.plocha > 5 and x.cena > 1000) as cena_m2,
      percentile_cont(0.5) within group (order by x.dni) filter (where not x.aktivny and x.isty and x.naposledy > now() - interval '180 days') as doba,
      count(*) filter (where not x.aktivny and x.isty and x.naposledy > now() - interval '180 days') as doba_n
    from x where p_typ = 'byt' and p_izby is null and x.izby between 1 and 9
    group by 1
  )
  select jsonb_build_object(
    'okres', v_okres, 'okresy', to_jsonb(v_okresy), 'typ', p_typ, 'izby', p_izby, 'od', v_start,
    'mesiace', coalesce((select jsonb_agg(jsonb_build_object('od', od, 'do', do_, 'neuplny', neuplny, 'na_trhu', na_trhu, 'nove', nove, 'zmiznute', zmiznute,
        'doba', round(doba::numeric), 'doba_n', doba_n, 'cena_m2', round(cena_m2::numeric), 'zlacnene', zlacnene, 'zlacnene_pct', round(zlacnene_pct::numeric, 1)) order by od) from mesiace), '[]'::jsonb),
    'teraz', (select jsonb_build_object(
        'na_trhu', count(*) filter (where aktivny),
        'sukromni', count(*) filter (where aktivny and coalesce(predajca_typ, '') <> 'rk'),
        'cena_m2', round((percentile_cont(0.5) within group (order by cena::numeric / plocha) filter (where aktivny and plocha > 5 and cena > 1000))::numeric),
        'cena', round((percentile_cont(0.5) within group (order by cena) filter (where aktivny and cena > 1000))::numeric),
        'dni_na_trhu', round((percentile_cont(0.5) within group (order by dni) filter (where aktivny and isty))::numeric),
        'nove_30', count(*) filter (where isty and zac > current_date - 30),
        'zmiznute_30', count(*) filter (where not aktivny and naposledy > now() - interval '30 days'),
        'doba_90', round((percentile_cont(0.5) within group (order by dni) filter (where not aktivny and isty and naposledy > now() - interval '90 days'))::numeric),
        'doba_90_n', count(*) filter (where not aktivny and isty and naposledy > now() - interval '90 days'),
        'znova', count(*) filter (where aktivny and znova)) from x),
    'izby_prehlad', coalesce((select jsonb_agg(jsonb_build_object('izby', izby, 'na_trhu', na_trhu, 'cena_m2', round(cena_m2::numeric), 'doba', round(doba::numeric), 'doba_n', doba_n) order by izby) from izby), '[]'::jsonb),
    'najdlhsie', coalesce((select jsonb_agg(t) from (
        select jsonb_build_object('id', x.id, 'nazov', x.nazov, 'url', x.url, 'portal', x.portal, 'obec', x.obec, 'cena', x.cena, 'plocha', x.plocha, 'izby', x.izby,
          'zac', x.zac, 'dni', x.dni, 'isty', x.isty, 'znova', x.znova, 'zlacnel', coalesce(z.zlacnel, 0),
          'zmena_pct', case when z.prva > 0 and x.cena > 0 and x.cena <> z.prva then round((x.cena / z.prva - 1) * 100, 1) end) as t
        from x left join zmena z on z.id = x.id
        where x.aktivny and coalesce(x.predajca_typ, '') <> 'rk'
        order by x.dni desc, x.id limit 10) q), '[]'::jsonb),
    'zlacnene', coalesce((select jsonb_agg(t) from (
        select jsonb_build_object('id', x.id, 'nazov', x.nazov, 'url', x.url, 'portal', x.portal, 'obec', x.obec, 'cena', x.cena, 'prva', z.prva, 'zlacnel', z.zlacnel,
          'zmena_pct', round((x.cena / z.prva - 1) * 100, 1), 'dni', x.dni, 'rk', x.predajca_typ = 'rk') as t
        from x join zmena z on z.id = x.id
        where x.aktivny and z.prva > 0 and x.cena > 0 and x.cena < z.prva
        order by x.cena / z.prva, x.id limit 10) q), '[]'::jsonb)
  ) into v_vysledok;
  return v_vysledok;
end $$;
revoke execute on function public.trh_prehlad(text, text, integer) from public, anon;
grant execute on function public.trh_prehlad(text, text, integer) to authenticated;

-- ---------------------------------------------------------------- pripomienka 1. dňa v mesiaci (administrátorom)
create or replace function public.trh_pripominat(p_zapnute boolean) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform _over_aktivny();
  if not ja_admin() then raise exception 'Nastaviť to môže administrátor.' using errcode = '42501'; end if;
  perform _nk_ulozit('trh_pripomenut', case when coalesce(p_zapnute, true) then 'true' else 'false' end, aktivna_kancelaria());
  return coalesce(p_zapnute, true);
end $$;
revoke execute on function public.trh_pripominat(boolean) from public, anon;
grant execute on function public.trh_pripominat(boolean) to authenticated;

create or replace function public.trh_pripominat_stav() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(_nk('trh_pripomenut', aktivna_kancelaria()), 'true') <> 'false'
$$;
revoke execute on function public.trh_pripominat_stav() from public, anon;
grant execute on function public.trh_pripominat_stav() to authenticated;

create or replace function public._trh_mesiac_cron() returns integer
language plpgsql security definer set search_path = public as $$
declare v_mesiac text; v_n int := 0;
begin
  v_mesiac := (array['január', 'február', 'marec', 'apríl', 'máj', 'jún', 'júl', 'august', 'september', 'október', 'november', 'december'])
              [extract(month from (current_date - interval '1 month'))::int];
  insert into pripomienky (makler_id, cas, poznamka, druh, kancelaria_id)
  select m.id, now(), '📊 Prehľad trhu za ' || v_mesiac || ' je pripravený – v sekcii Trh nájdeš čísla zo skenera aj hotový príspevok na Facebook a Instagram.',
         'pripomienka', k.id
  from kancelarie k join makleri m on m.kancelaria_id = k.id and m.aktivny and m.rola = 'admin'
  where k.aktivna and coalesce(array_length(k.okresy, 1), 0) > 0
    and coalesce(_nk('trh_pripomenut', k.id), 'true') <> 'false'
    and not exists (select 1 from pripomienky p where p.makler_id = m.id and p.poznamka like '📊 Prehľad trhu za %' and p.vytvorene > now() - interval '20 days');
  get diagnostics v_n = row_count;
  return v_n;
end $$;
revoke execute on function public._trh_mesiac_cron() from public, anon, authenticated;

do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'trh-mesiac';
    -- 1. deň v mesiaci o 8:00 UTC (9:00 v zime, 10:00 v lete)
    perform cron.schedule('trh-mesiac', '0 8 1 * *', 'select public._trh_mesiac_cron()');
  end if;
end $$;
