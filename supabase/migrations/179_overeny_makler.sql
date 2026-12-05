-- =====================================================================
-- 179: Overený maklér / Overená kancelária – rozbaľovací odznak na portáli
--  * portal_preverenia() vracia pri každom platnom odznaku aj to, čo kupujúci uvidí po kliknutí:
--    odporúčanie (vlastný text alebo predvolený na portáli), výhody a zoznam overených bodov
--  * výhody (RSc., prax, obchody, recenzie, členstvo, zálohy, poistenie, AML, rýchla odpoveď) sa ukážu
--    LEN pri bode kontrolného zoznamu označenom ako splnený – čo hlavný správca neoveril, na portál nejde
--  * preverenie_nahlad(id): ten istý obsah pre náhľad v Správe zákazníkov (len hlavný správca)
-- =====================================================================
create or replace function public._pv_sklon(n bigint, jeden text, dva text, pat text)
 returns text language sql immutable as $$
  select n::text || ' ' || case when n = 1 then jeden when n between 2 and 4 then dva else pat end
$$;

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
begin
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
  if k->'poistenie'->>'s' = 'ok' then
    v := v || jsonb_build_array(jsonb_build_object('t', 'Poistenie zodpovednosti za škodu', 'd', 'pre prípad chyby pri obchode'));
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
      (1, 'totoznost', 'totožnosť'), (2, 'opravnenie', 'oprávnenie na realitnú činnosť'), (3, 'kancelaria', 'potvrdenie od kancelárie'),
      (4, 'prax', 'prax'), (5, 'obchody', 'uzavreté obchody'), (6, 'referencie', 'referencie klientov'), (7, 'recenzie', 'recenzie'),
      (8, 'zmluvy', 'zmluvy a províziu'), (9, 'zalohy', 'zálohy'), (10, 'poistenie', 'poistenie'), (11, 'goaml', 'goAML'),
      (12, 'aml_skolenie', 'školenie AML'), (13, 'inzeraty', 'pravdivosť inzerátov'), (14, 'dopyt', 'odpoveď na dopyt'),
      (15, 'skolenia', 'školenia'), (16, 'clenstvo', 'členstvo v asociácii'), (17, 'facebook', 'recenzie na Facebooku')) x(poradie, kluc, nazov)
    order by poradie
  loop
    if k->b.kluc->>'s' = 'ok' then o := o || b.nazov; end if;
  end loop;
  return jsonb_build_object(
    'do', p.platne_do,
    'od', coalesce(p.schvalene::date, p.platne_od),
    'text', nullif(left(btrim(coalesce(u->>'odporucanie', '')), 300), ''),
    'vyhody', v,
    'overene', to_jsonb(o));
end $$;
revoke all on function public._preverenie_verejne(public.preverenia) from public, anon, authenticated;
revoke all on function public._pv_sklon(bigint, text, text, text) from anon;

-- portál: platné odznaky aj s obsahom po kliknutí
create or replace function public.portal_preverenia()
 returns jsonb language sql stable security definer set search_path = public as $$
  select case when coalesce((select hodnota = 'true' from nastavenia where kluc = 'preverenia_portal'), false) then
    jsonb_build_object(
      'makleri', coalesce((select jsonb_object_agg(p.makler_id::text, _preverenie_verejne(p))
                           from preverenia p join makleri m on m.id = p.makler_id and m.aktivny
                           where p.druh = 'makler' and p.stav = 'aktivne' and p.platne_do >= current_date), '{}'::jsonb),
      'kancelarie', coalesce((select jsonb_object_agg(k.slug, _preverenie_verejne(p))
                              from preverenia p join kancelarie k on k.id = p.kancelaria_id
                              where p.druh = 'kancelaria' and p.stav = 'aktivne' and p.platne_do >= current_date), '{}'::jsonb))
  else jsonb_build_object('makleri', '{}'::jsonb, 'kancelarie', '{}'::jsonb) end
$$;
grant execute on function public.portal_preverenia() to anon, authenticated;

-- náhľad v Správe zákazníkov: čo uvidí kupujúci (podľa uložených údajov, bez ohľadu na stav a prepínač)
create or replace function public.preverenie_nahlad(p_id bigint)
 returns jsonb language plpgsql stable security definer set search_path = public as $$
declare p preverenia;
begin
  if not je_hlavny_spravca() then raise exception 'Len pre hlavného správcu.'; end if;
  select * into p from preverenia where id = p_id;
  if not found then return null; end if;
  return _preverenie_verejne(p);
end $$;
revoke all on function public.preverenie_nahlad(bigint) from public, anon;
grant execute on function public.preverenie_nahlad(bigint) to authenticated;
