-- =====================================================================
-- 187: Overenie – žiadosť z portálu, pripomienka pred koncom platnosti, počítadlo záujmu,
--      pečať na webe makléra / kancelárie, roky praxe, ktoré samy pribúdajú
-- =====================================================================

-- ---------------------------------------------------------------- A) žiadosť o overenie z portálu
create or replace function public._preverenia_spravca() returns uuid
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select m.id from hlavni_spravcovia h join makleri m on m.id = h.user_id where m.aktivny order by h.vytvorene limit 1),
    (select id from makleri where aktivny and rola = 'admin' order by vytvorene limit 1))
$$;
revoke all on function public._preverenia_spravca() from public, anon, authenticated;

create or replace function public.portal_ziadost_overenie(p_druh text, p_nazov text, p_telefon text, p_email text,
                                                          p_udaje jsonb default null, p_overenie jsonb default null) returns text
language plpgsql security definer set search_path = public as $$
declare
  v_nazov text := nullif(left(btrim(regexp_replace(coalesce(p_nazov, ''), '\s+', ' ', 'g')), 160), '');
  v_tel text := nullif(btrim(coalesce(p_telefon, '')), '');
  v_email text := lower(nullif(left(btrim(coalesce(p_email, '')), 160), ''));
  v_kanc text := nullif(left(btrim(coalesce(p_udaje->>'kancelaria', '')), 160), '');
  v_web text := nullif(left(btrim(coalesce(p_udaje->>'web', '')), 300), '');
  v_oblast text := nullif(left(btrim(coalesce(p_udaje->>'oblast', '')), 300), '');
  v_sprava text := nullif(left(btrim(coalesce(p_udaje->>'sprava', '')), 1500), '');
  v_komu uuid; v_id bigint;
begin
  if coalesce(p_overenie->>'med', '') <> '' then return 'ok'; end if;
  if p_druh is null or p_druh not in ('makler', 'kancelaria') then raise exception 'Vyberte, či ste maklér alebo kancelária.' using errcode = '22023'; end if;
  perform _portal_overenie('portal-overenie', 'overenie', p_overenie);
  if v_nazov is null or length(v_nazov) < 2 then
    raise exception '%', case when p_druh = 'kancelaria' then 'Napíšte názov kancelárie.' else 'Napíšte meno a priezvisko.' end using errcode = '22023';
  end if;
  if v_tel is not null then
    v_tel := _tel_norm(v_tel);
    if v_tel is null then raise exception 'Skontrolujte telefónne číslo.' using errcode = '22023'; end if;
  end if;
  if v_email is not null and v_email !~ '^[a-z0-9._%+-]+@[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*\.[a-z]{2,}$' then
    raise exception 'Skontrolujte e-mailovú adresu.' using errcode = '22023';
  end if;
  if v_tel is null and v_email is null then raise exception 'Doplňte telefón alebo e-mail, aby sme sa vám mohli ozvať.' using errcode = '22023'; end if;
  if v_web is not null and v_web !~* '^https?://' then v_web := 'https://' || v_web; end if;
  if v_web is not null and v_web !~ '^https?://[^[:space:]"''<>]+$' then v_web := null; end if;

  perform pg_advisory_xact_lock(918276, 1);
  if (select count(*) from preverenia where zdroj = 'formulár na portáli' and vytvorene > now() - interval '1 hour') >= 10 then
    raise exception 'Príliš veľa žiadostí naraz. Skúste to o chvíľu.' using errcode = '54000';
  end if;
  if exists (select 1 from preverenia where zdroj = 'formulár na portáli' and stav = 'ziadost' and vytvorene > now() - interval '1 day'
              and lower(nazov) = lower(v_nazov) and coalesce(email, '') = coalesce(v_email, '') and coalesce(telefon, '') = coalesce(v_tel, '')) then
    return 'ok';
  end if;

  insert into preverenia (druh, nazov, kancelaria_text, telefon, email, web, oblast, stav, zdroj, poznamky, cena)
  values (p_druh, v_nazov, case when p_druh = 'makler' then v_kanc end, v_tel, v_email, v_web, v_oblast, 'ziadost', 'formulár na portáli',
          case when v_sprava is not null then 'Správa zo žiadosti: ' || v_sprava end, case when p_druh = 'kancelaria' then 149 else 79 end)
  returning id into v_id;

  v_komu := _preverenia_spravca();
  if v_komu is not null then
    insert into pripomienky (makler_id, cas, poznamka, druh)
    values (v_komu, now(), left('🏅 Nová žiadosť o overenie: ' || v_nazov || case when p_druh = 'kancelaria' then ' (kancelária)' else ' (maklér)' end ||
            coalesce(', ' || v_tel, '') || coalesce(', ' || v_email, '') || '. Nájdeš ju v Správe zákazníkov → Preverenia.', 500), 'pripomienka');
  end if;
  return 'ok';
end $$;
revoke execute on function public.portal_ziadost_overenie(text, text, text, text, jsonb, jsonb) from public;
grant execute on function public.portal_ziadost_overenie(text, text, text, text, jsonb, jsonb) to anon, authenticated;

-- ---------------------------------------------------------------- B) pripomienka pred koncom platnosti pečate (30 a 7 dní)
alter table public.preverenia add column if not exists koniec_pripomenuty int;

create or replace function public._preverenia_koniec() returns int
language plpgsql security definer set search_path = public as $$
declare r record; v_komu uuid := _preverenia_spravca(); v_dni int; n int := 0;
begin
  update preverenia set koniec_pripomenuty = null where koniec_pripomenuty is not null and (platne_do is null or platne_do > current_date + 30);
  if v_komu is null then return 0; end if;
  for r in select * from preverenia where stav = 'aktivne' and platne_do between current_date and current_date + 30 order by platne_do loop
    v_dni := r.platne_do - current_date;
    continue when not ((v_dni <= 7 and coalesce(r.koniec_pripomenuty, 99) > 7) or (v_dni > 7 and r.koniec_pripomenuty is null));
    insert into pripomienky (makler_id, cas, poznamka, druh)
    values (v_komu, now(), left('🏅 Pečať ' || case when r.druh = 'kancelaria' then 'Overená kancelária' else 'Overený maklér' end || ' – ' || r.nazov ||
            case when v_dni = 0 then ' končí dnes' when v_dni = 1 then ' končí zajtra' else ' končí o ' || v_dni || ' dní' end ||
            ' (' || to_char(r.platne_do, 'FMDD. FMMM. YYYY') || '). Ak má pokračovať, zapíš platbu v Správe zákazníkov → Preverenia – inak z portálu zmizne.', 500), 'pripomienka');
    update preverenia set koniec_pripomenuty = case when v_dni <= 7 then 7 else 30 end where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke execute on function public._preverenia_koniec() from public, anon, authenticated;
do $$ begin perform cron.unschedule('preverenia-koniec'); exception when others then null; end $$;
select cron.schedule('preverenia-koniec', '11 6 * * *', 'select public._preverenia_koniec()');

-- ---------------------------------------------------------------- C) počítadlo záujmu o pečať
create table if not exists public.preverenia_statistika (
  preverenie_id bigint not null references public.preverenia(id) on delete cascade,
  den date not null default current_date,
  rozbalenia int not null default 0,
  kontakty int not null default 0,
  primary key (preverenie_id, den)
);
alter table public.preverenia_statistika enable row level security;
revoke all on public.preverenia_statistika from anon, authenticated;
grant select on public.preverenia_statistika to authenticated;
drop policy if exists preverenia_statistika_spravca on public.preverenia_statistika;
create policy preverenia_statistika_spravca on public.preverenia_statistika for select to authenticated using (public.je_hlavny_spravca());

-- p_kluc = 'm:<id makléra>' alebo 'k:<slug kancelárie>', p_typ = 'rozbalenie' | 'kontakt'
create or replace function public.portal_pv_udalost(p_kluc text, p_typ text) returns void
language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if p_typ is null or p_typ not in ('rozbalenie', 'kontakt') or p_kluc is null or length(p_kluc) > 80 then return; end if;
  if p_kluc ~ '^m:[0-9a-f-]{36}$' then
    select p.id into v_id from preverenia p where p.druh = 'makler' and p.makler_id = substr(p_kluc, 3)::uuid and _preverenie_na_portali(p);
  elsif p_kluc like 'k:%' then
    select p.id into v_id from preverenia p join kancelarie k on k.id = p.kancelaria_id
     where p.druh = 'kancelaria' and k.slug = substr(p_kluc, 3) and _preverenie_na_portali(p);
  end if;
  if v_id is null then return; end if;
  insert into preverenia_statistika (preverenie_id, den, rozbalenia, kontakty)
  values (v_id, current_date, (p_typ = 'rozbalenie')::int, (p_typ = 'kontakt')::int)
  on conflict (preverenie_id, den) do update
    set rozbalenia = least(preverenia_statistika.rozbalenia + (p_typ = 'rozbalenie')::int, 100000),
        kontakty = least(preverenia_statistika.kontakty + (p_typ = 'kontakt')::int, 100000);
end $$;
revoke execute on function public.portal_pv_udalost(text, text) from public;
grant execute on function public.portal_pv_udalost(text, text) to anon, authenticated;

-- ---------------------------------------------------------------- D) pečať na webe makléra / kancelárie
create or replace function public.web_pecat(p_adresa text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare w weby; p preverenia;
begin
  w := _web_podla(p_adresa);
  if w.id is null then return null; end if;
  if w.kancelaria then
    select x.* into p from preverenia x where x.druh = 'kancelaria' and x.kancelaria_id = w.kancelaria_id and _preverenie_na_portali(x) order by x.id limit 1;
  else
    select x.* into p from preverenia x where x.druh = 'makler' and x.makler_id = w.makler_id and _preverenie_na_portali(x) order by x.id limit 1;
  end if;
  if p.id is null then return null; end if;
  return jsonb_strip_nulls(jsonb_build_object('druh', p.druh, 'do', p.platne_do,
    'zena', case when p.druh = 'makler' and (case p.udaje->>'pohlavie' when 'z' then true when 'm' then false
                                              else btrim(split_part(p.nazov, ',', 1)) ~* '(ová|á)$' end) then true end));
end $$;
revoke execute on function public.web_pecat(text) from public;
grant execute on function public.web_pecat(text) to anon, authenticated;

-- ---------------------------------------------------------------- E) roky praxe na weboch maklérov samy pribúdajú
-- web si pamätá rok, v ktorom maklér číslo zadal (yearsAt); zobrazené roky = years + (tento rok − yearsAt)
update weby set koncept = koncept || jsonb_build_object('yearsAt', extract(year from current_date)::int::text)
 where not kancelaria and koncept is not null and (koncept->>'years') ~ '^\d{1,2}\+?$' and not (koncept ? 'yearsAt');
update weby set zverejnene = zverejnene || jsonb_build_object('yearsAt', extract(year from current_date)::int::text)
 where not kancelaria and zverejnene is not null and (zverejnene->>'years') ~ '^\d{1,2}\+?$' and not (zverejnene ? 'yearsAt');
-- web makléra s overenou praxou: roky podľa overenia (napr. prax od 2011 → 15 rokov v roku 2026)
update weby w set
  koncept = case when (w.koncept->>'years') ~ '^\d{1,2}\+?$' then w.koncept || jsonb_build_object('years', x.roky::text, 'yearsAt', extract(year from current_date)::int::text) else w.koncept end,
  zverejnene = case when (w.zverejnene->>'years') ~ '^\d{1,2}\+?$' then w.zverejnene || jsonb_build_object('years', x.roky::text, 'yearsAt', extract(year from current_date)::int::text) else w.zverejnene end
from (select p.makler_id, extract(year from current_date)::int - (p.udaje->>'prax_od')::int as roky
        from preverenia p where p.druh = 'makler' and p.makler_id is not null and p.stav = 'aktivne'
         and p.kontroly->'prax'->>'s' = 'ok' and (p.udaje->>'prax_od') ~ '^\d{4}$') x
where not w.kancelaria and w.makler_id = x.makler_id and x.roky between 1 and 99;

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
               when m.pv_web ~ '^https?://[^[:space:]"''<>]+$' then m.pv_web end))
      order by m.poradie nulls last, m.ponuk desc, m.meno) from m where m.ponuk > 0 or m.web is not null or m.overeny), '[]'::jsonb),
    'kancelarie', coalesce((select jsonb_object_agg(k, _portal_kancelaria(k)) from (select distinct kanc k from m where m.ponuk > 0 or m.web is not null or m.overeny) x), '{}'::jsonb))
$function$;
revoke execute on function public.portal_makleri() from public;
grant execute on function public.portal_makleri() to anon, authenticated;
