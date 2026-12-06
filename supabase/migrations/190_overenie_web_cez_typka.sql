-- =====================================================================
-- 190: Overenie a web cez Týpka
--  * karta overeného makléra odkazuje len na web z Týpka (cudzí web z overenia sa už neukazuje)
--  * ukážka webu pripravená z overenia: web_ukazka(token) → stranka.html?ukazka=<token>
--  * portal_pecat: či má maklér web z Týpka a či je pre neho pripravená ukážka
--  * pečať k webu z Týpka so zľavou 50 % a s mesačnou platbou → pripomínanie konca platnosti
--    sa po každej platbe začína odznova (mesačné platby)
-- =====================================================================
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
        -- roky praxe: overené majú prednosť; roky z webu samy pribúdajú od roku, keď ich maklér zadal (yearsAt)
        'roky', coalesce(m.pv_roky, case when (m.web->>'years') ~ '^\d{1,2}\+?$' then
                  least(99, rtrim(m.web->>'years', '+')::int + case when (m.web->>'yearsAt') ~ '^\d{4}$'
                    then greatest(extract(year from current_date)::int - (m.web->>'yearsAt')::int, 0) else 0 end) end),
        'web', case when m.web is not null then
                 case when m.domena is not null and m.domena_pripojena is not null then 'https://' || m.domena || '/'
                      else 'https://app.realitnytypek.sk/stranka.html?m=' || m.adresa end
               end))
      order by m.poradie nulls last, m.ponuk desc, m.meno) from m where m.ponuk > 0 or m.web is not null or m.overeny), '[]'::jsonb),
    'kancelarie', coalesce((select jsonb_object_agg(k, _portal_kancelaria(k)) from (select distinct kanc k from m where m.ponuk > 0 or m.web is not null or m.overeny) x), '{}'::jsonb))
$function$;
revoke execute on function public.portal_makleri() from public;
grant execute on function public.portal_makleri() to anon, authenticated;

-- ---------------------------------------------------------------- ukážka webu z overenia
create or replace function public._preverenie_ma_web(p public.preverenia) returns boolean
language sql stable security definer set search_path = public as $$
  select case when p.druh = 'kancelaria'
    then exists (select 1 from weby w where w.kancelaria and w.kancelaria_id = p.kancelaria_id and w.zverejnene is not null)
    else exists (select 1 from weby w where not w.kancelaria and w.makler_id = p.makler_id and w.zverejnene is not null) end
$$;
revoke all on function public._preverenie_ma_web(public.preverenia) from public, anon, authenticated;

create or replace function public.web_ukazka(p_token text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare p preverenia; ka preverenia; v_zena boolean; v_roky int; v_kanc text; v_oblast text; v_foto text;
begin
  if p_token is null or p_token !~ '^[0-9a-f]{40}$' then return null; end if;
  select x.* into p from preverenia x where x.pecat_token = p_token and x.druh = 'makler' and x.stav in ('schvalene', 'aktivne');
  if p.id is null then return null; end if;
  select x.* into ka from preverenia x where x.id = p.nadradena_id;
  v_zena := case p.udaje->>'pohlavie' when 'z' then true when 'm' then false else btrim(split_part(p.nazov, ',', 1)) ~* '(ová|á)$' end;
  v_roky := case when (p.udaje->>'prax_od') ~ '^\d{4}$' then nullif(greatest(extract(year from current_date)::int - (p.udaje->>'prax_od')::int, 0), 0) end;
  v_kanc := coalesce(nullif(btrim(coalesce(p.kancelaria_text, '')), ''), ka.nazov,
                     (select k.nazov from makleri m join kancelarie k on k.id = m.kancelaria_id where m.id = p.makler_id));
  v_oblast := nullif(regexp_replace(btrim(coalesce(p.oblast, ka.oblast, '')), '\s+', ' ', 'g'), '');
  v_foto := coalesce(case when p.foto ~ '^https://' then p.foto end,
                     (select case when m.foto like 'data:image/%' then m.foto end from makleri m where m.id = p.makler_id));
  return jsonb_build_object('ukazka', true,
    'makler', jsonb_strip_nulls(jsonb_build_object('meno_cele', p.nazov, 'meno', p.nazov, 'telefon', p.telefon, 'email', p.email, 'foto', v_foto,
                                                   'pohlavie', case when v_zena then 'zena' else 'muz' end)),
    'web', jsonb_strip_nulls(jsonb_build_object('name', p.nazov, 'phone', p.telefon, 'email', p.email, 'photo', v_foto,
             'area', v_oblast, 'office', v_kanc,
             'years', v_roky::text, 'yearsAt', case when v_roky is not null then extract(year from current_date)::int::text end,
             'addr', nullif(btrim(coalesce(p.udaje->>'adresa_kancelarie', ka.adresa, '')), ''))),
    'pecat', jsonb_strip_nulls(jsonb_build_object('druh', 'makler', 'zena', case when v_zena then true end)));
end $$;
revoke execute on function public.web_ukazka(text) from public;
grant execute on function public.web_ukazka(text) to anon, authenticated;

create or replace function public.portal_pecat(p_token text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_strip_nulls(jsonb_build_object('druh', p.druh, 'nazov', p.nazov, 'do', p.platne_do,
    'zena', case when p.druh = 'makler' and (case p.udaje->>'pohlavie' when 'z' then true when 'm' then false
                                              else btrim(split_part(p.nazov, ',', 1)) ~* '(ová|á)$' end) then true end,
    'web', case when _preverenie_ma_web(p) then true end,
    'ukazka', case when p.druh = 'makler' and not _preverenie_ma_web(p) then true end))
  from preverenia p
  where p_token ~ '^[0-9a-f]{40}$' and p.pecat_token = p_token and p.stav = 'aktivne' and p.platne_do >= current_date
$$;
revoke execute on function public.portal_pecat(text) from public;
grant execute on function public.portal_pecat(text) to anon, authenticated;

-- ---------------------------------------------------------------- pripomínanie konca platnosti aj pri mesačných platbách
alter table public.preverenia add column if not exists koniec_pripomenuty_do date;
update public.preverenia set koniec_pripomenuty_do = platne_do where koniec_pripomenuty is not null and koniec_pripomenuty_do is null;
create or replace function public._preverenia_koniec() returns int
language plpgsql security definer set search_path = public as $$
declare r record; v_komu uuid := _preverenia_spravca(); v_dni int; n int := 0;
begin
  -- po zapísaní ďalšej platby (zmene platnosti) sa pripomínanie začína odznova – dôležité pri mesačných platbách
  update preverenia set koniec_pripomenuty = null, koniec_pripomenuty_do = null
   where koniec_pripomenuty is not null and (platne_do is null or platne_do > current_date + 30 or koniec_pripomenuty_do is distinct from platne_do);
  if v_komu is null then return 0; end if;
  for r in select * from preverenia where stav = 'aktivne' and platne_do between current_date and current_date + 30 order by platne_do loop
    v_dni := r.platne_do - current_date;
    continue when not ((v_dni <= 7 and coalesce(r.koniec_pripomenuty, 99) > 7) or (v_dni > 7 and r.koniec_pripomenuty is null));
    -- pri mesačnej platbe (posledné obdobie kratšie ako 2 mesiace) stačí pripomienka týždeň vopred
    continue when v_dni > 7 and coalesce((select pl.obdobie_do - pl.obdobie_od < 62 from preverenia_platby pl where pl.preverenie_id = r.id order by pl.obdobie_do desc limit 1), false);
    insert into pripomienky (makler_id, cas, poznamka, druh)
    values (v_komu, now(), left('🏅 Pečať ' || case when r.druh = 'kancelaria' then 'Overená kancelária' else 'Overený maklér' end || ' – ' || r.nazov ||
            case when v_dni = 0 then ' končí dnes' when v_dni = 1 then ' končí zajtra' else ' končí o ' || v_dni || ' dní' end ||
            ' (' || to_char(r.platne_do, 'FMDD. FMMM. YYYY') || '). Ak má pokračovať, zapíš platbu v Správe zákazníkov → Preverenia – inak z portálu zmizne.', 500), 'pripomienka');
    update preverenia set koniec_pripomenuty = case when v_dni <= 7 then 7 else 30 end, koniec_pripomenuty_do = r.platne_do where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke execute on function public._preverenia_koniec() from public, anon, authenticated;

-- ---------------------------------------------------------------- automatická odpoveď: zľava k webu (len ak text ešte nikto neupravil)
update nastavenia set hodnota = replace(hodnota,
  'Cena pečate na rok: realitná kancelária 149 €, maklér 79 €, maklér overenej kancelárie 49 €. Platí sa až po úspešnom overení.',
  E'Cena pečate na rok: realitná kancelária 149 €, maklér 79 €, maklér overenej kancelárie 49 €. Platí sa až po úspešnom overení.\n\nK osobnému webu z Realitného týpka je pečať makléra o polovicu lacnejšia: 39,50 € ročne alebo 3,29 € mesačne. Po overení vám pošleme ukážku webu pripravenú z vašich údajov, vyskúšate ho 14 dní zadarmo.')
 where kluc = 'preverenia_odpoved_text' and hodnota not like '%3,29 €%';
