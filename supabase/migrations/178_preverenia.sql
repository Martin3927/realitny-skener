-- =====================================================================
-- 178: Preverené realitné kancelárie a makléri (odznak na portáli Týpkove nehnuteľnosti)
--  * eviduje, preveruje a rozhoduje iba hlavný správca (Správa zákazníkov → Preverenia)
--  * preverenie = kancelária alebo maklér; maklér môže patriť pod preverenú kanceláriu, alebo je samostatný
--  * atribúty (prax, obchody, oprávnenie, goAML, poistenie, školenia, recenzie…) sú v udaje,
--    kontrolný zoznam (splnené / nesplnené / netýka sa + poznámka) v kontroly – zoznam bodov drží aplikácia
--  * platí sa až po schválení: platbu sa nedá zapísať, kým preverenie nie je schválené;
--    zapísaná platba posunie „platné do“ a zapne odznak (stav aktivne)
--  * na portáli sa odznak ukáže len pri prepojenom účte v Týpkovi, s platnou platbou
--    a až keď hlavný správca zapne odznaky na portáli (nastavenia.preverenia_portal = 'true'; predvolene vypnuté)
-- =====================================================================
create table if not exists public.preverenia (
  id bigint generated always as identity primary key,
  druh text not null check (druh in ('kancelaria', 'makler')),
  nadradena_id bigint references public.preverenia(id) on delete restrict,   -- maklér pod preverenou kanceláriou
  kancelaria_id bigint references public.kancelarie(id) on delete set null,  -- prepojenie na kanceláriu v Týpkovi (druh kancelaria)
  makler_id uuid references public.makleri(id) on delete set null,           -- prepojenie na makléra v Týpkovi (druh makler)
  nazov text not null check (length(btrim(nazov)) between 1 and 160),       -- názov kancelárie / meno makléra
  kancelaria_text text check (kancelaria_text is null or length(kancelaria_text) <= 160), -- maklér: kancelária mimo zoznamu
  ico text check (ico is null or length(ico) <= 20),
  adresa text check (adresa is null or length(adresa) <= 300),
  kontakt_meno text check (kontakt_meno is null or length(kontakt_meno) <= 120),
  telefon text check (telefon is null or length(telefon) <= 60),
  email text check (email is null or length(email) <= 160),
  web text check (web is null or length(web) <= 300),
  oblast text check (oblast is null or length(oblast) <= 300),               -- kde pôsobí
  stav text not null default 'ziadost'
    check (stav in ('ziadost', 'preverovanie', 'doplnit', 'schvalene', 'aktivne', 'zamietnute', 'odobrate')),
  udaje jsonb not null default '{}'::jsonb check (jsonb_typeof(udaje) = 'object' and length(udaje::text) <= 20000),
  kontroly jsonb not null default '{}'::jsonb check (jsonb_typeof(kontroly) = 'object' and length(kontroly::text) <= 20000),
  cena numeric(10,2) check (cena is null or cena >= 0),                       -- ročne s DPH
  platne_od date,
  platne_do date,
  dovod text check (dovod is null or length(dovod) <= 2000),                  -- dôvod zamietnutia / odobratia / čo doplniť
  zdroj text check (zdroj is null or length(zdroj) <= 120),                   -- odkiaľ žiadosť prišla
  poznamky text check (poznamky is null or length(poznamky) <= 5000),
  historia jsonb not null default '[]'::jsonb check (jsonb_typeof(historia) = 'array'),
  schvalene timestamptz,
  vytvorene timestamptz not null default now(),
  upravene timestamptz not null default now(),
  check (druh = 'makler' or (nadradena_id is null and makler_id is null and kancelaria_text is null)),
  check (druh = 'kancelaria' or kancelaria_id is null),
  check (platne_do is null or platne_od is null or platne_do >= platne_od)
);
create unique index if not exists preverenia_makler_jeden on public.preverenia (makler_id) where makler_id is not null;
create unique index if not exists preverenia_kancelaria_jedna on public.preverenia (kancelaria_id) where kancelaria_id is not null;
create index if not exists preverenia_nadradena on public.preverenia (nadradena_id) where nadradena_id is not null;
create index if not exists preverenia_stav on public.preverenia (stav);

create table if not exists public.preverenia_platby (
  id bigint generated always as identity primary key,
  preverenie_id bigint not null references public.preverenia(id) on delete cascade,
  datum date not null default current_date,
  suma numeric(10,2) not null check (suma >= 0),
  obdobie_od date not null,
  obdobie_do date not null,
  cislo_faktury text check (cislo_faktury is null or length(cislo_faktury) <= 60),
  poznamka text check (poznamka is null or length(poznamka) <= 500),
  zapisal uuid default auth.uid(),
  vytvorene timestamptz not null default now(),
  check (obdobie_do >= obdobie_od)
);
create index if not exists preverenia_platby_prev on public.preverenia_platby (preverenie_id, obdobie_do desc);

-- ---------------------------------------------------------------- pravidlá pri zápise
create or replace function public.preverenia_pred_zapisom() returns trigger
 language plpgsql security definer set search_path = public as $$
declare v_druh text;
begin
  new.upravene := now();
  new.nazov := btrim(new.nazov);
  if new.nadradena_id is not null then
    if new.nadradena_id = new.id then raise exception 'Maklér nemôže byť sám sebe kanceláriou.'; end if;
    select druh into v_druh from preverenia where id = new.nadradena_id;
    if v_druh is distinct from 'kancelaria' then raise exception 'Maklér môže patriť len pod preverenú kanceláriu.'; end if;
    new.kancelaria_text := null;
  end if;
  if tg_op = 'UPDATE' and new.druh <> old.druh then raise exception 'Druh preverenia (kancelária / maklér) sa nedá zmeniť.'; end if;
  -- odznak (aktivne) sa zapína zapísanou platbou; ručne sa dá vrátiť do iného stavu
  if new.stav = 'aktivne' and new.platne_do is null then
    raise exception 'Odznak sa zapne až po zapísaní platby.';
  end if;
  if tg_op = 'INSERT' or new.stav is distinct from old.stav then
    if new.stav = 'schvalene' and (tg_op = 'INSERT' or old.stav <> 'aktivne') then new.schvalene := now(); end if;
    new.historia := coalesce(new.historia, '[]'::jsonb) || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
      'kedy', now(), 'stav', new.stav, 'kto', auth.uid(),
      'dovod', case when new.stav in ('doplnit', 'zamietnute', 'odobrate') then nullif(btrim(coalesce(new.dovod, '')), '') end)));
  end if;
  return new;
end $$;
drop trigger if exists preverenia_pred_zapisom on public.preverenia;
create trigger preverenia_pred_zapisom before insert or update on public.preverenia
  for each row execute function public.preverenia_pred_zapisom();

-- kanceláriu s maklérmi sa nedá zmazať (najprv makléri); zrozumiteľná hláška namiesto chyby cudzieho kľúča
create or replace function public.preverenia_pred_zmazanim() returns trigger
 language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from preverenia p where p.nadradena_id = old.id) then
    raise exception 'Kancelária má pod sebou maklérov – najprv ich zmaž alebo presuň.';
  end if;
  return old;
end $$;
drop trigger if exists preverenia_pred_zmazanim on public.preverenia;
create trigger preverenia_pred_zmazanim before delete on public.preverenia
  for each row execute function public.preverenia_pred_zmazanim();

-- platí sa až po schválení
create or replace function public.preverenia_platba_pred() returns trigger
 language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from preverenia p where p.id = new.preverenie_id and p.stav in ('schvalene', 'aktivne')) then
    raise exception 'Platiť sa dá až po schválení preverenia.';
  end if;
  return new;
end $$;
drop trigger if exists preverenia_platba_pred on public.preverenia_platby;
create trigger preverenia_platba_pred before insert on public.preverenia_platby
  for each row execute function public.preverenia_platba_pred();

-- platba posunie platnosť a zapne odznak; zmazaná platba platnosť prepočíta (bez platby → späť na schválené)
create or replace function public.preverenia_po_platbe() returns trigger
 language plpgsql security definer set search_path = public as $$
declare v_id bigint := coalesce(new.preverenie_id, old.preverenie_id); v_od date; v_do date;
begin
  select min(obdobie_od), max(obdobie_do) into v_od, v_do from preverenia_platby where preverenie_id = v_id;
  update preverenia p set
    platne_od = v_od, platne_do = v_do,
    stav = case when v_do is null and p.stav = 'aktivne' then 'schvalene'
                when v_do is not null and p.stav = 'schvalene' then 'aktivne'
                else p.stav end
  where p.id = v_id and (p.platne_od is distinct from v_od or p.platne_do is distinct from v_do
                         or (v_do is null and p.stav = 'aktivne') or (v_do is not null and p.stav = 'schvalene'));
  return null;
end $$;
drop trigger if exists preverenia_po_platbe on public.preverenia_platby;
create trigger preverenia_po_platbe after insert or delete on public.preverenia_platby
  for each row execute function public.preverenia_po_platbe();

-- ---------------------------------------------------------------- práva: iba hlavný správca
alter table public.preverenia enable row level security;
alter table public.preverenia_platby enable row level security;
revoke all on public.preverenia, public.preverenia_platby from anon;
grant select, insert, update, delete on public.preverenia, public.preverenia_platby to authenticated;
drop policy if exists preverenia_spravca on public.preverenia;
create policy preverenia_spravca on public.preverenia for all to authenticated
  using (public.je_hlavny_spravca()) with check (public.je_hlavny_spravca());
drop policy if exists preverenia_platby_spravca on public.preverenia_platby;
create policy preverenia_platby_spravca on public.preverenia_platby for all to authenticated
  using (public.je_hlavny_spravca()) with check (public.je_hlavny_spravca());

-- ---------------------------------------------------------------- pomocné funkcie pre Správu zákazníkov
-- kancelárie a makléri v Týpkovi (na prepojenie preverenia s účtom)
create or replace function public.preverenia_typek()
 returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not je_hlavny_spravca() then raise exception 'Len pre hlavného správcu.'; end if;
  return jsonb_build_object(
    'kancelarie', coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'nazov', k.nazov, 'typ', k.typ, 'aktivna', k.aktivna) order by k.nazov)
                            from kancelarie k where k.slug <> 'trh-kontaktov'), '[]'::jsonb),
    'makleri', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'meno', _meno_cele(m.titul_pred, m.meno, m.titul_za), 'kancelaria_id', m.kancelaria_id,
                                                             'aktivny', m.aktivny, 'telefon', m.telefon, 'email', m.email) order by m.meno)
                         from makleri m), '[]'::jsonb));
end $$;
revoke all on function public.preverenia_typek() from public, anon;
grant execute on function public.preverenia_typek() to authenticated;

-- čo o prepojenom účte vie Týpek sám: recenzie, dokončené obchody za 12 mesiacov, aktívne ponuky, od kedy je v Týpkovi
create or replace function public.preverenie_v_typku(p_id bigint)
 returns jsonb language plpgsql stable security definer set search_path = public as $$
declare p preverenia;
begin
  if not je_hlavny_spravca() then raise exception 'Len pre hlavného správcu.'; end if;
  select * into p from preverenia where id = p_id;
  if not found then return null; end if;
  if p.druh = 'makler' and p.makler_id is not null then
    return jsonb_build_object(
      'od', (select vytvorene::date from makleri where id = p.makler_id),
      'aktivny', (select aktivny from makleri where id = p.makler_id),
      'recenzie', (select count(*) from recenzie r where r.makler_id = p.makler_id and r.stav = 'schvalena'),
      'recenzie_priemer', (select round(avg(hodnotenie)::numeric, 1) from recenzie r where r.makler_id = p.makler_id and r.stav = 'schvalena'),
      'obchody_12m', (select count(*) from obchody o where o.makler_id = p.makler_id and o.stav = 'dokonceny' and coalesce(o.uzavrete, o.upravene) > now() - interval '12 months'),
      'ponuky', (select count(*) from nehnutelnosti n where n.makler_id = p.makler_id and n.stav in ('aktivne', 'rezervovane')));
  end if;
  if p.druh = 'kancelaria' and p.kancelaria_id is not null then
    return jsonb_build_object(
      'od', (select vytvorene::date from kancelarie where id = p.kancelaria_id),
      'aktivny', (select aktivna from kancelarie where id = p.kancelaria_id),
      'makleri', (select count(*) from makleri m where m.kancelaria_id = p.kancelaria_id and m.aktivny),
      'recenzie', (select count(*) from recenzie r where r.kancelaria_id = p.kancelaria_id and r.stav = 'schvalena'),
      'recenzie_priemer', (select round(avg(hodnotenie)::numeric, 1) from recenzie r where r.kancelaria_id = p.kancelaria_id and r.stav = 'schvalena'),
      'obchody_12m', (select count(*) from obchody o where o.kancelaria_id = p.kancelaria_id and o.stav = 'dokonceny' and coalesce(o.uzavrete, o.upravene) > now() - interval '12 months'),
      'ponuky', (select count(*) from nehnutelnosti n where n.kancelaria_id = p.kancelaria_id and n.stav in ('aktivne', 'rezervovane')));
  end if;
  return null;
end $$;
revoke all on function public.preverenie_v_typku(bigint) from public, anon;
grant execute on function public.preverenie_v_typku(bigint) to authenticated;

-- odznaky na portáli: zapnúť / vypnúť (predvolene vypnuté)
create or replace function public.preverenia_portal()
 returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  if not je_hlavny_spravca() then raise exception 'Len pre hlavného správcu.'; end if;
  return coalesce((select hodnota = 'true' from nastavenia where kluc = 'preverenia_portal'), false);
end $$;
revoke all on function public.preverenia_portal() from public, anon;
grant execute on function public.preverenia_portal() to authenticated;

create or replace function public.preverenia_portal_nastav(p_zapnute boolean)
 returns boolean language plpgsql security definer set search_path = public as $$
begin
  if not je_hlavny_spravca() then raise exception 'Len pre hlavného správcu.'; end if;
  insert into nastavenia (kluc, hodnota) values ('preverenia_portal', case when p_zapnute then 'true' else 'false' end)
  on conflict (kluc) do update set hodnota = excluded.hodnota;
  return p_zapnute;
end $$;
revoke all on function public.preverenia_portal_nastav(boolean) from public, anon;
grant execute on function public.preverenia_portal_nastav(boolean) to authenticated;

-- ---------------------------------------------------------------- portál: platné odznaky (verejné)
-- len prepojené účty, schválené a zaplatené, platné dnes, a len keď sú odznaky na portáli zapnuté
create or replace function public.portal_preverenia()
 returns jsonb language sql stable security definer set search_path = public as $$
  select case when coalesce((select hodnota = 'true' from nastavenia where kluc = 'preverenia_portal'), false) then
    jsonb_build_object(
      'makleri', coalesce((select jsonb_object_agg(p.makler_id::text, jsonb_build_object('do', p.platne_do))
                           from preverenia p join makleri m on m.id = p.makler_id and m.aktivny
                           where p.druh = 'makler' and p.stav = 'aktivne' and p.platne_do >= current_date), '{}'::jsonb),
      'kancelarie', coalesce((select jsonb_object_agg(k.slug, jsonb_build_object('do', p.platne_do))
                              from preverenia p join kancelarie k on k.id = p.kancelaria_id
                              where p.druh = 'kancelaria' and p.stav = 'aktivne' and p.platne_do >= current_date), '{}'::jsonb))
  else jsonb_build_object('makleri', '{}'::jsonb, 'kancelarie', '{}'::jsonb) end
$$;
grant execute on function public.portal_preverenia() to anon, authenticated;
