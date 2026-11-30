-- Server „vyťažený“ (30. 11. 2026): databáza bola každých 10 minút preťažená behom skenera a vtedy padali
-- dotazy maklérov v aplikácii (časový limit 8 s).
--  • skener_nacitat_po: skener číta inzeráty po stranách od posledného načítaného (nie „preskoč prvých N“).
--    Predtým databáza pri každej ďalšej strane znova prešla všetky predchádzajúce – posledná strana trvala 2,1 s,
--    teraz 0,04 s. Skener dostane presne to isté (všetky inzeráty s odhadom), len rýchlejšie. Staré skener_nacitat ostáva.
--  • skener_na_archiv: výber inzerátov na archiváciu počíta značky a prevzatia raz pre všetky inzeráty naraz,
--    nie zvlášť pre každý – rovnaký výsledok (overené na živých dátach), 2,4 s → 0,03 s.

create or replace function public.skener_nacitat_po(p_kluc text, p_po text default null, p_pocet integer default 500)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform _over_skener(p_kluc);
  return coalesce((
    select jsonb_agg(r order by id) from (
      select i.id, to_jsonb(i) || jsonb_build_object(
          '_odhad', case when o.median is null then null else jsonb_build_object(
            'median', o.median, 'rozdiel_pct', o.rozdiel_pct, 'skupina', o.skupina, 'n', o.n, 'jednotka', o.jednotka) end,
          'podhodnotene', coalesce(o.podhodnotene, false)) as r
      from inzeraty i left join odhady o on o.inzerat_id = i.id
      where p_po is null or i.id > p_po
      order by i.id
      limit least(greatest(coalesce(p_pocet, 500), 1), 2000)
    ) x), '[]'::jsonb);
end $$;
revoke all on function public.skener_nacitat_po(text, text, integer) from public;
grant execute on function public.skener_nacitat_po(text, text, integer) to anon;

create or replace function public.skener_na_archiv(p_kluc text, p_pocet integer default 40)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_vzor text := _vzor_kancelarie();
begin
  perform _over_skener(p_kluc);
  return coalesce((
    with o as (select inzerat_id, bool_or(predajca_typ = 'sukromny') s, bool_or(predajca_typ = 'rk') r from oznacenia group by inzerat_id),
         p as (select inzerat_id, bool_or(makler_id is not null) prevzaty, max(pocet_hovorov) hovory from prevzatia group by inzerat_id),
         x as (select i.id, i.portal, i.url, i.predajca, i.duplikat_z, i.prvy_krat,
                      coalesce(case when o.s then 'sukromny' when o.r then 'rk' end, i.predajca_typ) <> 'rk' as sukr,
                      coalesce(p.prevzaty, false) as prevzaty, coalesce(p.hovory, 0) > 0 as volany
               from inzeraty i left join o on o.inzerat_id = i.id left join p on p.inzerat_id = i.id
               where i.aktivny and i.url is not null),
         a as (select inzerat_id,
                      (cardinality(fotky) = 0 and cardinality(fotky_portal) > 0 and coalesce(aktualizovane, ulozene) < now() - interval '6 hours') as znova
               from archiv)
    select jsonb_agg(y) from (
      select x.id, x.portal, x.url, (x.sukr or x.prevzaty or x.volany or (v_vzor is not null and x.predajca ilike v_vzor)) as fotky, x.sukr as sukromny
      from x left join a on a.inzerat_id = x.id
      where a.inzerat_id is null
         or (a.znova and (x.sukr or x.prevzaty or (v_vzor is not null and x.predajca ilike v_vzor and x.duplikat_z is null)))
      order by (a.inzerat_id is null) desc, (x.sukr or x.prevzaty or (v_vzor is not null and x.predajca ilike v_vzor)) desc, x.prvy_krat desc
      limit p_pocet) y), '[]'::jsonb);
end $$;
