-- 163: poradie maklérov (určuje administrátor, platí v zoznamoch v Týpkovi aj na webe kancelárie) a úspešnosť makléra vo Výkone
alter table public.makleri add column if not exists poradie integer;
comment on column public.makleri.poradie is 'Poradie makléra v zoznamoch (menšie = vyššie); null = na konci podľa mena. Nastavuje administrátor v Makléroch.';

-- uloží poradie: p_ids = makléri vlastnej kancelárie v želanom poradí; koho v zozname niet, ide za nich; prázdny zoznam = späť podľa mena
create or replace function public.ulozit_poradie_maklerov(p_ids uuid[])
 returns void language plpgsql security definer set search_path = public as $$
declare v_k bigint := aktivna_kancelaria();
begin
  perform _over_admin();
  if p_ids is null or coalesce(array_length(p_ids, 1), 0) = 0 then
    update makleri set poradie = null where kancelaria_id = v_k and poradie is not null;
    return;
  end if;
  update makleri m set poradie = x.ord
    from unnest(p_ids) with ordinality as x(id, ord)
    where m.id = x.id and m.kancelaria_id = v_k and m.poradie is distinct from x.ord;
  update makleri m set poradie = null
    where m.kancelaria_id = v_k and m.poradie is not null and not (m.id = any(p_ids));
end $$;
revoke execute on function public.ulozit_poradie_maklerov(uuid[]) from public, anon;
grant execute on function public.ulozit_poradie_maklerov(uuid[]) to authenticated;

-- výkon: oslovení a získaní predávajúci (na percento úspešnosti), makléri v nastavenom poradí
create or replace function public._vykon(p_od timestamptz, p_do timestamptz, p_kancelaria bigint default null)
 returns jsonb language sql stable security definer set search_path = public as $$
  with k as (select coalesce(p_kancelaria, aktivna_kancelaria(), 1) as id)
  select jsonb_build_object(
    'od', p_od, 'do', p_do,
    'nove_sukromne', (select count(*) from inzeraty i left join oznacenia o on o.inzerat_id = i.id and o.kancelaria_id = (select id from k)
                      where i.prvy_krat >= p_od and i.prvy_krat < p_do and i.duplikat_z is null
                        and i.okres = any(coalesce((select okresy from kancelarie where id = (select id from k)), '{}'))
                        and coalesce(o.predajca_typ, i.predajca_typ) <> 'rk'),
    -- súkromné inzeráty z obdobia, ktoré nikto neprevzal, nevolal ani im nepísal (aspoň 24 h staré)
    'nevyuzite_sukromne', (select count(*) from inzeraty i left join oznacenia o on o.inzerat_id = i.id and o.kancelaria_id = (select id from k)
                      where i.prvy_krat >= p_od and i.prvy_krat < p_do and i.prvy_krat < now() - interval '24 hours' and i.duplikat_z is null
                        and i.okres = any(coalesce((select okresy from kancelarie where id = (select id from k)), '{}'))
                        and coalesce(o.predajca_typ, i.predajca_typ) <> 'rk'
                        and not exists (select 1 from prevzatia p where p.inzerat_id = i.id and p.kancelaria_id = (select id from k)
                                        and (p.makler_id is not null or p.pocet_hovorov > 0 or p.sms is not null or p.email is not null))
                        and not exists (select 1 from aktivity a where a.inzerat_id = i.id and a.kancelaria_id = (select id from k))),
    'makleri', coalesce((
      select jsonb_agg(r order by (r->>'poradie')::int nulls last, r->>'meno') from (
        select jsonb_build_object(
          'id', m.id, 'meno', coalesce(nullif(m.meno, ''), m.email), 'aktivny', m.aktivny, 'rola', m.rola, 'poradie', m.poradie,
          'prevzate', count(a.id) filter (where a.typ = 'prevzatie'),
          'hovory', count(a.id) filter (where a.typ = 'hovor'),
          -- úspešnosť: koľko rôznych predávajúcich (inzerátov) v období oslovil hovorom a koľko z nich získal do ponuky
          'osloveni', count(distinct a.inzerat_id) filter (where a.typ = 'hovor'),
          'ziskani', count(distinct a.inzerat_id) filter (where a.typ = 'hovor' and a.vysledok = 'Získaný do ponuky'),
          'sms', count(a.id) filter (where a.typ = 'sms'),
          'emaily', count(a.id) filter (where a.typ = 'email'),
          'uvolnene', count(a.id) filter (where a.typ = 'uvolnenie' and coalesce(a.poznamka, '') not like 'automaticky%'),
          'auto_uvolnene', count(a.id) filter (where a.typ = 'uvolnenie' and a.poznamka like 'automaticky%'),
          'predlzene', count(a.id) filter (where a.typ = 'predlzenie'),
          'vysledky', coalesce((select jsonb_object_agg(v.vysledok, v.n) from (
                         select coalesce(vysledok, 'Iné') vysledok, count(*) n from aktivity
                         where makler_id = m.id and kancelaria_id = (select id from k) and typ = 'hovor' and vytvorene >= p_od and vytvorene < p_do
                         group by 1) v), '{}'::jsonb),
          'schrankovanie', (select count(*) from schrankovanie s
                            where s.vytvoril = m.id and s.kancelaria_id = (select id from k) and s.vytvorene >= p_od and s.vytvorene < p_do),
          'drzi', (select count(*) from prevzatia p where p.makler_id = m.id and p.kancelaria_id = (select id from k)),
          'posledna', max(a.vytvorene)
        ) r
        from makleri m
        left join aktivity a on a.makler_id = m.id and a.kancelaria_id = (select id from k) and a.vytvorene >= p_od and a.vytvorene < p_do
        where m.kancelaria_id = (select id from k)
        group by m.id
      ) x), '[]'::jsonb)
  )
$$;

-- web kancelárie: tím v poradí z Týpka (vlastné poradie v editore webu má stále prednosť)
CREATE OR REPLACE FUNCTION public._verejny_web_kancelarie(w weby, v_obsah jsonb, v_nahlad boolean)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'druh', 'kancelaria', 'adresa', w.adresa, 'domena', case when w.domena_pripojena is not null then w.domena end,
    'web', v_obsah, 'nahlad', v_nahlad, 'zverejnene_kedy', w.zverejnene_kedy,
    'ponuky', coalesce((select jsonb_agg(((_web_ponuka(n) - 'makler' - 'popis' - 'vybavenie' - 'specialne') || jsonb_build_object('makler_id', n.makler_id, 'slug', _slug_ponuky(n)))
                                         order by (n.stav = 'aktivne') desc, n.exkluzivne desc, n.upravene desc)
                        from nehnutelnosti n join makleri m on m.id = n.makler_id and m.aktivny
                        where n.stav in ('aktivne', 'rezervovane') and n.web_kancelarie and n.kancelaria_id = w.kancelaria_id), '[]'::jsonb),
    'predane', coalesce((select jsonb_agg(x order by x->>'upravene' desc) from (
                          select ((_web_ponuka(n) - 'makler' - 'popis' - 'vybavenie' - 'specialne') || jsonb_build_object('makler_id', n.makler_id, 'slug', _slug_ponuky(n))) as x
                          from nehnutelnosti n join makleri m on m.id = n.makler_id
                          where n.stav = 'predane' and n.web_kancelarie and n.kancelaria_id = w.kancelaria_id and n.upravene > now() - interval '3 years'
                          order by n.upravene desc limit 36) t), '[]'::jsonb),
    'makleri', coalesce((select jsonb_agg(verejny_makler(m.id) || jsonb_build_object('admin', m.rola = 'admin', 'obce', to_jsonb(coalesce(m.obce, '{}')),
                           'slug', _web_adresa(m.meno),
                           'web', (select jsonb_build_object('adresa', x.adresa, 'domena', case when x.domena_pripojena is not null then x.domena end)
                                   from weby x where x.makler_id = m.id and not x.kancelaria and x.zverejnene is not null))
                         order by m.poradie nulls last, m.meno) from makleri m where m.aktivny and m.kancelaria_id = w.kancelaria_id), '[]'::jsonb),
    'recenzie', verejne_recenzie(null, w.kancelaria_id),
    'google', _nk('google_recenzie', w.kancelaria_id)::jsonb - 'place_id',
    'kancelaria', vzhlad_kancelarie(w.kancelaria_id), 'kancelaria_id', w.kancelaria_id)
$function$;
