-- 165: hovor zapísaný administrátorom za makléra (inzerát je pridelený maklérovi) sa vo Výkone a v pondelkovom e-maile ráta maklérovi
alter table public.aktivity add column if not exists za_makler_id uuid;
comment on column public.aktivity.za_makler_id is 'Maklér, ktorému sa aktivita ráta v štatistikách, keď ju za neho zapísal niekto iný (inak null = makler_id).';
create index if not exists aktivity_za_makler on public.aktivity (za_makler_id) where za_makler_id is not null;

-- staré hovory: zapísal ich administrátor pri inzeráte, ktorý vtedy už držal iný maklér (a drží ho dodnes)
update public.aktivity a set za_makler_id = p.makler_id
  from public.prevzatia p
  where p.inzerat_id = a.inzerat_id and p.kancelaria_id = a.kancelaria_id
    and a.typ = 'hovor' and a.za_makler_id is null
    and p.makler_id is not null and p.makler_id <> a.makler_id and p.prevzate <= a.vytvorene
    and exists (select 1 from public.makleri m where m.id = a.makler_id and m.rola = 'admin');

create or replace function public.zapisat_hovor(p_inzerat text, p_vysledok text, p_poznamka text)
 returns jsonb language plpgsql security definer set search_path = public as $$
declare m makleri; z inzeraty; v_nehn text; v_cas timestamptz; v_pokus int; v_ma uuid; k bigint := aktivna_kancelaria(); v_tel text; v_vys jsonb := '{}'::jsonb;
begin
  perform _moj_alebo_prevezmi(p_inzerat);
  -- komu inzerát patrí (admin môže zapísať hovor za makléra, ktorému ho pridelil)
  select makler_id into v_ma from prevzatia where inzerat_id = p_inzerat and kancelaria_id = k;
  v_ma := coalesce(v_ma, auth.uid());
  if coalesce(trim(p_vysledok), '') = '' then
    raise exception 'Vyberte, ako dopadol hovor.';
  end if;
  update prevzatia set posledny_vysledok = p_vysledok, posledna_poznamka = nullif(trim(p_poznamka), ''),
    posledny_hovor = now(), pocet_hovorov = pocet_hovorov + 1, upravene = now()
  where inzerat_id = p_inzerat and kancelaria_id = k;
  -- hovor zapísaný za makléra, ktorému inzerát patrí, sa v štatistikách ráta jemu (za_makler_id); kto ho zapísal, ostáva v makler_id
  insert into aktivity (inzerat_id, makler_id, za_makler_id, typ, vysledok, poznamka, kancelaria_id)
    values (p_inzerat, auth.uid(), nullif(v_ma, auth.uid()), 'hovor', p_vysledok, nullif(trim(p_poznamka), ''), k);
  -- telefónne číslo napísané do poznámky sa uloží ako telefón predajcu (ak k inzerátu ešte žiadne nemáme)
  v_tel := substring(coalesce(p_poznamka, '') from '(?:\+421|00421|0)[ ]?9[0-9]{2}[ /.-]?[0-9]{3}[ /.-]?[0-9]{3}');
  if v_tel is not null and not exists (select 1 from _telefony_inzeratov(k) t where t.inzerat_id = p_inzerat)
     and not exists (select 1 from telefony t where t.inzerat_id = p_inzerat and t.kancelaria_id = k) then
    insert into telefony (inzerat_id, kancelaria_id, telefon, zadal, zadane) values (p_inzerat, k, v_tel, auth.uid(), now())
    on conflict do nothing;
    v_vys := jsonb_build_object('telefon', v_tel);
  end if;
  -- nový hovor → staršie „Znova zavolať“ k tomuto inzerátu už netreba (len v tejto kancelárii)
  update pripomienky set zrusena = now()
  where inzerat_id = p_inzerat and druh = 'volat' and hotovo is null and zrusena is null and kancelaria_id = k;
  select * into z from inzeraty where id = p_inzerat;
  if p_vysledok = 'Nedvíha' then
    v_cas := _cas_volat_znova(now());
    v_pokus := _pokusy_nedviha(p_inzerat, now(), k);
    insert into pripomienky (makler_id, vytvoril, inzerat_id, cas, poznamka, druh, email_odoslany, kancelaria_id)
    values (v_ma, auth.uid(), p_inzerat, v_cas,
            left('Znova zavolať: ' || coalesce(_nazov_inzeratu(z), 'inzerát') || ' – predajca nedvíhal (' ||
                 to_char(now() at time zone 'Europe/Bratislava', 'FMDD. FMMM. "o" HH24:MI') || ', ' || v_pokus || '. pokus)', 500),
            'volat', now(), k);   -- e-mail sa pri tejto pripomienke neposiela
    return v_vys || jsonb_build_object('volat_znova', v_cas, 'pokus', v_pokus);
  end if;
  if p_vysledok = 'Získaný do ponuky' then
    select * into m from makleri where id = v_ma;
    v_nehn := case z.typ when 'byt' then coalesce(z.izby || '-izbový byt', 'byt') when 'dom' then 'rodinný dom' when 'pozemok' then 'pozemok'
                         when 'chata' then 'chatu' when 'garaz' then 'garáž' else 'nehnuteľnosť' end;
    insert into spravy (makler_id, text, typ, kluc, kancelaria_id)
    values (null, '🎉 ' || _osl(m) || case when _rod(m) = 'zena' then ' získala' else ' získal' end || ' do ponuky ' || v_nehn ||
                  coalesce(', ' || nullif(z.obec, ''), '') || '! Gratulujeme 👏', 'uspech', 'uspech:' || p_inzerat || ':' || v_ma, k)
    on conflict do nothing;
  end if;
  return v_vys;
end $$;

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
                         where coalesce(za_makler_id, makler_id) = m.id and kancelaria_id = (select id from k) and typ = 'hovor' and vytvorene >= p_od and vytvorene < p_do
                         group by 1) v), '{}'::jsonb),
          'schrankovanie', (select count(*) from schrankovanie s
                            where s.vytvoril = m.id and s.kancelaria_id = (select id from k) and s.vytvorene >= p_od and s.vytvorene < p_do),
          'drzi', (select count(*) from prevzatia p where p.makler_id = m.id and p.kancelaria_id = (select id from k)),
          'posledna', max(a.vytvorene)
        ) r
        from makleri m
        left join aktivity a on coalesce(a.za_makler_id, a.makler_id) = m.id and a.kancelaria_id = (select id from k) and a.vytvorene >= p_od and a.vytvorene < p_do
        where m.kancelaria_id = (select id from k)
        group by m.id
      ) x), '[]'::jsonb)
  )
$$;

create or replace function public._tyzden_maklera(p_makler uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  m makleri; w weby; v_kn text;
  v_dnes date := (now() at time zone 'Europe/Bratislava')::date;
  v_od date := v_dnes - 7; v_do date := v_dnes - 1;
  v_web jsonb; v_sk jsonb; v_prip jsonb; v_prip_n int; ids bigint[];
begin
  select * into m from makleri where id = p_makler and aktivny;
  if m.id is null then return null; end if;
  select nazov into v_kn from kancelarie where id = m.kancelaria_id;

  -- osobný web (len zverejnený)
  if _ma_pristup_m(p_makler, 'web') then
    select * into w from weby where makler_id = p_makler and not coalesce(kancelaria, false) and zverejnene_kedy is not null order by id limit 1;
    if w.id is not null then
      select array_agg(id) into ids from nehnutelnosti where makler_id = p_makler and stav in ('aktivne', 'rezervovane');
      v_web := jsonb_build_object(
        'adresa', w.adresa,
        'domena', case when w.domena_pripojena is not null then w.domena end,
        'navstevy', (select coalesce(sum(pocet), 0) from web_zobrazenia where web_id = w.id and den between v_od and v_do),
        'navstevy_pred', (select coalesce(sum(pocet), 0) from web_zobrazenia where web_id = w.id and den between v_od - 7 and v_od - 1),
        'kliky', (select coalesce(sum(pocet), 0) from web_kliky where web_id = w.id and den between v_od and v_do),
        'kontakty_pocet', (select count(*) from web_kontakty where web_id = w.id and (vytvorene at time zone 'Europe/Bratislava')::date between v_od and v_do),
        'kontakty', coalesce((select jsonb_agg(jsonb_build_object('meno', k.meno, 'zdroj', k.zdroj, 'co', left(coalesce(k.co, ''), 120), 'kedy', k.vytvorene) order by k.vytvorene desc)
                              from (select * from web_kontakty where web_id = w.id and (vytvorene at time zone 'Europe/Bratislava')::date between v_od and v_do
                                    order by vytvorene desc limit 6) k), '[]'::jsonb),
        'top', (select jsonb_build_object('id', n.id, 'nazov', coalesce(nullif(trim(n.nazov), ''), concat_ws(', ', n.typ, n.obec)), 'pocet', z.s)
                from (select nehnutelnost_id, sum(pocet) s from zobrazenia_ponuk
                      where nehnutelnost_id = any(coalesce(ids, '{}')) and den between v_od and v_do group by 1 order by 2 desc limit 1) z
                join nehnutelnosti n on n.id = z.nehnutelnost_id));
    end if;
  end if;

  -- skener
  if _ma_pristup_m(p_makler, 'inzeraty') then
    v_sk := jsonb_build_object(
      'prevzal', (select count(*) from aktivity where makler_id = p_makler and typ = 'prevzatie' and (vytvorene at time zone 'Europe/Bratislava')::date between v_od and v_do),
      'hovory', (select count(*) from aktivity where coalesce(za_makler_id, makler_id) = p_makler and typ = 'hovor' and (vytvorene at time zone 'Europe/Bratislava')::date between v_od and v_do),
      'ziskane', (select count(*) from aktivity where coalesce(za_makler_id, makler_id) = p_makler and typ = 'hovor' and vysledok = 'Získaný do ponuky' and (vytvorene at time zone 'Europe/Bratislava')::date between v_od and v_do),
      'stretnutia', (select count(*) from aktivity where coalesce(za_makler_id, makler_id) = p_makler and typ = 'hovor' and vysledok = 'Záujem – stretnutie dohodnuté' and (vytvorene at time zone 'Europe/Bratislava')::date between v_od and v_do),
      'auto_uvolnene', (select count(*) from aktivity where makler_id = p_makler and typ = 'uvolnenie' and poznamka like 'automaticky%' and (vytvorene at time zone 'Europe/Bratislava')::date between v_od and v_do),
      'drzi', (select count(*) from prevzatia where makler_id = p_makler),
      'bez_hovoru', (select count(*) from prevzatia where makler_id = p_makler and coalesce(pocet_hovorov, 0) = 0),
      'uvolni_dnes', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'nazov', x.nazov, 'kedy', x.kedy) order by x.kedy) from (
          select i.id, coalesce(_nazov_inzeratu(i), i.nazov) as nazov, p.upravene + interval '24 hours' as kedy
          from prevzatia p join inzeraty i on i.id = p.inzerat_id
          where p.makler_id = p_makler
            and ((p.upravene + interval '24 hours') at time zone 'Europe/Bratislava')::date <= v_dnes
            and coalesce(p.posledny_vysledok, '') not in ('Záujem – stretnutie dohodnuté', 'Získaný do ponuky')
            and not exists (select 1 from pripomienky r where r.inzerat_id = p.inzerat_id and r.makler_id = p.makler_id and r.druh = 'pripomienka'
                              and r.hotovo is null and r.zrusena is null and r.cas > now())
          order by p.upravene limit 6) x), '[]'::jsonb),
      'obce', to_jsonb(coalesce(m.obce, '{}')),
      'nove_obce', case when coalesce(array_length(m.obce, 1), 0) > 0 then
          (select count(*) from inzeraty i where i.aktivny and i.duplikat_z is null and coalesce(i.predajca_typ, '') <> 'rk'
             and i.obec = any(m.obce) and i.prvy_krat >= now() - interval '7 days') end,
      'volne_obce', case when coalesce(array_length(m.obce, 1), 0) > 0 then
          (select count(*) from inzeraty i where i.aktivny and i.duplikat_z is null and coalesce(i.predajca_typ, '') <> 'rk'
             and i.obec = any(m.obce)
             and not exists (select 1 from prevzatia p where p.inzerat_id = i.id and p.kancelaria_id = m.kancelaria_id and p.makler_id is not null)) end);
  end if;

  -- pripomienky na najbližších 7 dní
  select count(*) into v_prip_n from pripomienky
   where makler_id = p_makler and hotovo is null and zrusena is null and cas >= now() and cas < now() + interval '7 days'
     and coalesce(druh, 'pripomienka') <> 'uvolnenie';
  v_prip := coalesce((select jsonb_agg(jsonb_build_object('cas', x.cas, 'poznamka', left(coalesce(x.poznamka, ''), 120), 'druh', x.druh) order by x.cas) from (
      select * from pripomienky
      where makler_id = p_makler and hotovo is null and zrusena is null and cas >= now() and cas < now() + interval '7 days'
        and coalesce(druh, 'pripomienka') <> 'uvolnenie'
      order by cas limit 6) x), '[]'::jsonb);

  return jsonb_build_object('meno', m.meno, 'oslovenie', m.oslovenie, 'pohlavie', m.pohlavie, 'kancelaria', coalesce(v_kn, 'Realitná kancelária'),
    'od', v_od, 'do', v_do, 'web', v_web, 'skener', v_sk, 'pripomienky', v_prip, 'pripomienky_pocet', v_prip_n);
end $$;
