-- =====================================================================
-- 191: Výnimka pre web mimo Týpka
--  Karta overeného makléra odkazuje len na web z Týpka (190). Hlavný správca môže
--  v overení udeliť výnimku (udaje.web_vynimka) – vtedy sa ukáže aj web z poľa „Web“.
--  Web z Týpka má aj pri výnimke prednosť.
-- =====================================================================
create or replace function public.portal_makleri()
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with pv as (
    select p.makler_id, p.foto, p.telefon, p.email,
      -- cudzí web sa odkazuje len na výnimku, ktorú udelil hlavný správca
      case when coalesce(p.udaje->>'web_vynimka', '') = 'true' then p.web end as web,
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
        -- roky praxe: overené majú prednosť; roky z webu samy pribúdajú od roku, keď ich maklér zadal (yearsAt)
        'roky', coalesce(m.pv_roky, case when (m.web->>'years') ~ '^\d{1,2}\+?$' then
                  least(99, rtrim(m.web->>'years', '+')::int + case when (m.web->>'yearsAt') ~ '^\d{4}$'
                    then greatest(extract(year from current_date)::int - (m.web->>'yearsAt')::int, 0) else 0 end) end),
        'web', case when m.web is not null then
                 case when m.domena is not null and m.domena_pripojena is not null then 'https://' || m.domena || '/'
                      else 'https://app.realitnytypek.sk/stranka.html?m=' || m.adresa end
               when m.pv_web ~ '^https?://[^[:space:]"''<>]+$' then m.pv_web end))
      order by m.poradie nulls last, m.ponuk desc, m.meno) from m where m.ponuk > 0 or m.web is not null or m.overeny), '[]'::jsonb),
    'kancelarie', coalesce((select jsonb_object_agg(k, _portal_kancelaria(k)) from (select distinct kanc k from m where m.ponuk > 0 or m.web is not null or m.overeny) x), '{}'::jsonb))
$function$;
revoke execute on function public.portal_makleri() from public;
grant execute on function public.portal_makleri() to anon, authenticated;
