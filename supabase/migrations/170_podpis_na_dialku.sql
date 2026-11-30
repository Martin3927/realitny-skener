-- =====================================================================
-- 170: Podpis na diaľku – dohodu (PDF) podpíše klient prstom vo svojom mobile cez odkaz, bez externej služby
--  * maklér ponuky / obchodu (alebo administrátor) nahrá PDF a zadá, kto podpisuje (1 – 5 ľudí: meno, e-mail, telefón)
--  * každý podpisujúci dostane vlastný odkaz podpis.html?t=… (e-mailom z Týpka, alebo ho maklér pošle WhatsAppom / SMS)
--  * na stránke si prečíta dokument, overí sa 6-miestnym kódom z e-mailu (platí 15 minút, najviac 5 pokusov)
--    a podpíše sa prstom; zapíše sa čas, IP adresa a zariadenie
--  * keď podpíšu všetci, funkcia „podpis“ pripojí k PDF stranu „Záznam o podpise“ (podpisy, časy, overenie, odtlačok
--    pôvodného dokumentu), uloží podpísané PDF k ponuke / obchodu a pošle ho všetkým e-mailom
--  * súbory: súkromné úložisko podpisy/<kancelária>/<kľúč dokumentu>/dokument.pdf a podpisany.pdf – otvorí ich len ten,
--    kto má odkaz; pôvodné PDF sa po odoslaní nedá zmeniť ani zmazať
--  * pravosť: podpis.html?over=KÓD ukáže dátum, iniciály a odtlačok podpísaného PDF (súbor sa dá porovnať priamo na stránke)
-- =====================================================================
create table if not exists public.podpisy (
  id bigint generated always as identity primary key,
  kancelaria_id bigint not null references public.kancelarie(id) on delete cascade,
  token text not null unique check (token ~ '^[0-9a-f]{40,64}$'),
  kod text not null unique check (kod ~ '^[A-HJ-NP-Z2-9]{8}$'),
  druh text not null default 'ine' check (druh in ('sprostredkovanie', 'rezervacna', 'ine')),
  nazov text not null check (length(nazov) between 1 and 160),
  sprava text check (sprava is null or length(sprava) <= 600),
  nehnutelnost_id bigint references public.nehnutelnosti(id) on delete set null,
  obchod_id bigint references public.obchody(id) on delete set null,
  subor text not null check (length(subor) <= 200),
  odtlacok text check (odtlacok is null or odtlacok ~ '^[0-9a-f]{64}$'),
  velkost integer,
  stran integer,
  stav text not null default 'priprava' check (stav in ('priprava', 'caka', 'podpisane', 'zrusene')),
  podpisany_subor text check (podpisany_subor is null or length(podpisany_subor) <= 200),
  podpisany_odtlacok text check (podpisany_odtlacok is null or podpisany_odtlacok ~ '^[0-9a-f]{64}$'),
  pripojene jsonb not null default '{}',
  chyba text,
  pokusy_dokoncit integer not null default 0,
  dokoncuje timestamptz,
  vytvoril uuid not null,
  vytvorene timestamptz not null default now(),
  odoslane timestamptz,
  dokoncene timestamptz,
  zrusene timestamptz,
  zrusil uuid
);
create index if not exists podpisy_nehnutelnost on public.podpisy (nehnutelnost_id) where nehnutelnost_id is not null;
create index if not exists podpisy_obchod on public.podpisy (obchod_id) where obchod_id is not null;
create index if not exists podpisy_caka on public.podpisy (stav) where stav = 'caka';

create table if not exists public.podpisy_strany (
  id bigint generated always as identity primary key,
  podpis_id bigint not null references public.podpisy(id) on delete cascade,
  poradie integer not null default 1,
  meno text not null check (length(meno) between 3 and 120),
  email text not null check (length(email) <= 160 and email ~ '^[^\s@<>"]+@[^\s@<>"]+\.[^\s@<>"]+$'),
  telefon text check (telefon is null or length(telefon) <= 30),
  token text not null unique check (token ~ '^[0-9a-f]{40,64}$'),
  kod_hash text,
  kod_plati_do timestamptz,
  kod_pokusy integer not null default 0,
  kod_posledny timestamptz,
  kod_pocet integer not null default 0,
  pozvanka_odoslana timestamptz,
  otvorene timestamptz,
  overene timestamptz,
  podpis text check (podpis is null or (podpis like 'data:image/png;base64,%' and length(podpis) <= 300000)),
  podpisane timestamptz,
  ip text check (ip is null or length(ip) <= 100),
  zariadenie text check (zariadenie is null or length(zariadenie) <= 300)
);
create index if not exists podpisy_strany_podpis on public.podpisy_strany (podpis_id);

-- záznam o priebehu (nemaže sa, kým existuje podpis)
create table if not exists public.podpisy_zaznam (
  id bigint generated always as identity primary key,
  podpis_id bigint not null references public.podpisy(id) on delete cascade,
  strana_id bigint references public.podpisy_strany(id) on delete cascade,
  cas timestamptz not null default now(),
  udalost text not null check (udalost in ('vytvorene', 'odoslane', 'pozvanka', 'otvorene', 'kod', 'zly_kod', 'overene', 'podpisane', 'dokoncene', 'zrusene', 'odoslane_pdf')),
  ip text check (ip is null or length(ip) <= 100),
  zariadenie text check (zariadenie is null or length(zariadenie) <= 300),
  detail text check (detail is null or length(detail) <= 300)
);
create index if not exists podpisy_zaznam_podpis on public.podpisy_zaznam (podpis_id, cas);

alter table public.podpisy enable row level security;
alter table public.podpisy_strany enable row level security;
alter table public.podpisy_zaznam enable row level security;
revoke all on public.podpisy, public.podpisy_strany, public.podpisy_zaznam from anon, authenticated;

-- pripomienky k podpisom (zvonček makléra)
alter table public.pripomienky add column if not exists podpis_id bigint references public.podpisy(id) on delete cascade;
create index if not exists pripomienky_podpis on public.pripomienky (podpis_id) where podpis_id is not null;

-- ---------------------------------------------------------------- pomocné
-- IP adresa a zariadenie volajúceho (hlavičky, ktoré Supabase posiela do databázy)
create or replace function public._volajuci_ip() returns text
language sql stable as $$
  select nullif(left(trim(split_part(coalesce(
    nullif(current_setting('request.headers', true), '')::json->>'cf-connecting-ip',
    nullif(current_setting('request.headers', true), '')::json->>'x-forwarded-for',
    nullif(current_setting('request.headers', true), '')::json->>'x-real-ip', ''), ',', 1)), 100), '')
$$;
create or replace function public._volajuci_zariadenie() returns text
language sql stable as $$
  select nullif(left(coalesce(nullif(current_setting('request.headers', true), '')::json->>'user-agent', ''), 300), '')
$$;
revoke execute on function public._volajuci_ip() from public, anon, authenticated;
revoke execute on function public._volajuci_zariadenie() from public, anon, authenticated;

-- náhodný kód na overenie pravosti (8 znakov bez 0/O/1/I/L)
create or replace function public._podpis_novy_kod() returns text
language plpgsql volatile as $$
declare a text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; k text; b bytea;
begin
  loop
    b := extensions.gen_random_bytes(8); k := '';
    for i in 0..7 loop k := k || substr(a, (get_byte(b, i) % length(a)) + 1, 1); end loop;
    exit when not exists (select 1 from podpisy where kod = k);
  end loop;
  return k;
end $$;
revoke execute on function public._podpis_novy_kod() from public, anon, authenticated;

-- e-mail skrytý pre cudzích: j***@g***.sk
create or replace function public._email_skryty(p text) returns text
language sql immutable as $$
  select case when p is null or position('@' in p) = 0 then null else
    left(split_part(p, '@', 1), 1) || '***@' || left(split_part(p, '@', 2), 1) || '***' ||
    coalesce(substring(split_part(p, '@', 2) from '(\.[^.]+)$'), '') end
$$;

-- kto smie podpis vidieť a spravovať: administrátor kancelárie, kto ho založil, maklér ponuky alebo obchodu
create or replace function public._podpis_smie(p podpisy) returns boolean
language sql stable security definer set search_path = public as $$
  select p.kancelaria_id = aktivna_kancelaria() and ja_aktivny() and ma_pristup('nehnutelnosti')
    and (ja_admin() or p.vytvoril = auth.uid()
         or exists (select 1 from nehnutelnosti n where n.id = p.nehnutelnost_id and n.makler_id = auth.uid())
         or exists (select 1 from obchody o where o.id = p.obchod_id and o.makler_id = auth.uid()))
$$;
revoke execute on function public._podpis_smie(podpisy) from public, anon;
grant execute on function public._podpis_smie(podpisy) to authenticated;

drop policy if exists podpisy_citat on public.podpisy;
create policy podpisy_citat on public.podpisy for select to authenticated using (_podpis_smie(podpisy));
grant select on public.podpisy to authenticated;

create or replace function public._podpis_zapis(p_podpis bigint, p_strana bigint, p_udalost text, p_detail text default null) returns void
language sql security definer set search_path = public as $$
  insert into podpisy_zaznam (podpis_id, strana_id, udalost, ip, zariadenie, detail)
  values (p_podpis, p_strana, p_udalost, _volajuci_ip(), _volajuci_zariadenie(), left(p_detail, 300))
$$;
revoke execute on function public._podpis_zapis(bigint, bigint, text, text) from public, anon, authenticated;

-- celý podpis pre makléra (aj odkazy podpisujúcich)
create or replace function public._podpis_json(p podpisy) returns jsonb
language sql stable security definer set search_path = public as $$
  select to_jsonb(p) - 'chyba' || jsonb_build_object(
    'chyba', case when p.stav = 'caka' and p.pokusy_dokoncit > 0 then p.chyba end,
    'strany', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'poradie', s.poradie, 'meno', s.meno, 'email', s.email, 'telefon', s.telefon,
        'token', s.token, 'pozvanka_odoslana', s.pozvanka_odoslana, 'otvorene', s.otvorene, 'overene', s.overene, 'podpisane', s.podpisane) order by s.poradie, s.id)
      from podpisy_strany s where s.podpis_id = p.id), '[]'::jsonb),
    'zaznam', coalesce((select jsonb_agg(jsonb_build_object('cas', z.cas, 'udalost', z.udalost, 'strana_id', z.strana_id, 'ip', z.ip, 'detail', z.detail) order by z.cas, z.id)
      from podpisy_zaznam z where z.podpis_id = p.id), '[]'::jsonb),
    'vytvoril_meno', (select m.meno from makleri m where m.id = p.vytvoril))
$$;
revoke execute on function public._podpis_json(podpisy) from public, anon, authenticated;

-- ---------------------------------------------------------------- maklér: nový podpis
-- p: {druh, nazov, sprava, nehnutelnost_id | obchod_id, strany: [{meno, email, telefon}]}
-- vráti podpis s cestou, kam nahrať PDF (podpisy/<kancelária>/<kľúč>/dokument.pdf)
create or replace function public.podpis_novy(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_n nehnutelnosti; v_o obchody; v_kanc bigint; v_token text; v_druh text; v_nazov text; r podpisy; s jsonb; i int := 0; v_meno text; v_mail text;
begin
  perform _over_aktivny();
  if not ma_pristup('nehnutelnosti') then raise exception 'Nemáš prístup k ponukám.' using errcode = '42501'; end if;
  if jsonb_typeof(coalesce(p, 'null')) <> 'object' then raise exception 'Chýbajú údaje.'; end if;
  if coalesce(p->>'obchod_id', '') ~ '^\d{1,18}$' then
    select * into v_o from obchody where id = (p->>'obchod_id')::bigint;
    if not found or v_o.kancelaria_id <> aktivna_kancelaria() then raise exception 'Obchod sa nenašiel.'; end if;
    if not smie_obchody() or not (ja_admin() or v_o.makler_id = auth.uid()) then raise exception 'Na podpis môže poslať maklér obchodu alebo administrátor.' using errcode = '42501'; end if;
    v_kanc := v_o.kancelaria_id;
  end if;
  if coalesce(p->>'nehnutelnost_id', '') ~ '^\d{1,18}$' then
    select * into v_n from nehnutelnosti where id = (p->>'nehnutelnost_id')::bigint;
    if not found or v_n.kancelaria_id <> aktivna_kancelaria() then raise exception 'Ponuka sa nenašla.'; end if;
    if v_o.id is null and not (ja_admin() or v_n.makler_id = auth.uid()) then raise exception 'Na podpis môže poslať maklér ponuky alebo administrátor.' using errcode = '42501'; end if;
    v_kanc := v_n.kancelaria_id;
  elsif v_o.id is not null and v_o.nehnutelnost_id is not null and p->>'druh' = 'sprostredkovanie' then
    select * into v_n from nehnutelnosti where id = v_o.nehnutelnost_id and kancelaria_id = v_o.kancelaria_id;
  end if;
  if v_kanc is null then raise exception 'Podpis musí patriť k ponuke alebo k obchodu.'; end if;
  v_druh := case when p->>'druh' in ('sprostredkovanie', 'rezervacna') then p->>'druh' else 'ine' end;
  v_nazov := left(nullif(trim(coalesce(p->>'nazov', '')), ''), 160);
  if v_nazov is null then raise exception 'Napíš názov dokumentu.'; end if;
  if jsonb_typeof(p->'strany') <> 'array' or jsonb_array_length(p->'strany') = 0 then raise exception 'Pridaj aspoň jedného človeka, ktorý podpisuje.'; end if;
  if jsonb_array_length(p->'strany') > 5 then raise exception 'Podpisovať môže najviac 5 ľudí.'; end if;
  if (select count(*) from podpisy where kancelaria_id = v_kanc and vytvorene > now() - interval '1 day') >= 100 then raise exception 'Dnes už bolo poslaných priveľa dokumentov na podpis.'; end if;

  v_token := encode(extensions.gen_random_bytes(24), 'hex');
  insert into podpisy (kancelaria_id, token, kod, druh, nazov, sprava, nehnutelnost_id, obchod_id, subor, vytvoril)
  values (v_kanc, v_token, _podpis_novy_kod(), v_druh, v_nazov, nullif(left(trim(coalesce(p->>'sprava', '')), 600), ''),
          v_n.id, v_o.id, v_kanc::text || '/' || v_token || '/dokument.pdf', auth.uid())
  returning * into r;
  for s in select x from jsonb_array_elements(p->'strany') as t(x) loop
    i := i + 1;
    v_meno := left(trim(coalesce(s->>'meno', '')), 120);
    v_mail := lower(left(trim(coalesce(s->>'email', '')), 160));
    if length(v_meno) < 3 then raise exception 'Doplň meno a priezvisko %. človeka, ktorý podpisuje.', i; end if;
    if v_mail !~ '^[^\s@<>"]+@[^\s@<>"]+\.[^\s@<>"]+$' then raise exception 'E-mail človeka „%“ nie je správny – príde naň overovací kód.', v_meno; end if;
    insert into podpisy_strany (podpis_id, poradie, meno, email, telefon, token)
    values (r.id, i, v_meno, v_mail, nullif(left(trim(coalesce(s->>'telefon', '')), 30), ''), encode(extensions.gen_random_bytes(24), 'hex'));
  end loop;
  if (select count(distinct email) from podpisy_strany where podpis_id = r.id) < i then raise exception 'Každý, kto podpisuje, musí mať iný e-mail.'; end if;
  perform _podpis_zapis(r.id, null, 'vytvorene', v_nazov);
  return _podpis_json(r);
end $$;
revoke execute on function public.podpis_novy(jsonb) from public, anon;
grant execute on function public.podpis_novy(jsonb) to authenticated;

-- PDF je nahraté → dokument čaká na podpisy (odkazy začnú platiť)
create or replace function public.podpis_odoslat(p_id bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r podpisy;
begin
  perform _over_aktivny();
  select * into r from podpisy where id = p_id for update;
  if not found or not _podpis_smie(r) then raise exception 'Dokument sa nenašiel.'; end if;
  if r.stav <> 'priprava' then return _podpis_json(r); end if;
  if not exists (select 1 from storage.objects where bucket_id = 'podpisy' and name = r.subor) then raise exception 'PDF sa nenahralo – skús to znova.'; end if;
  update podpisy set stav = 'caka', odoslane = now() where id = r.id returning * into r;
  perform _podpis_zapis(r.id, null, 'odoslane', null);
  return _podpis_json(r);
end $$;
revoke execute on function public.podpis_odoslat(bigint) from public, anon;
grant execute on function public.podpis_odoslat(bigint) to authenticated;

-- zrušenie: odkazy prestanú platiť (podpísaný dokument sa už zrušiť nedá)
create or replace function public.podpis_zrusit(p_id bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r podpisy;
begin
  perform _over_aktivny();
  select * into r from podpisy where id = p_id for update;
  if not found or not _podpis_smie(r) then raise exception 'Dokument sa nenašiel.'; end if;
  if r.stav = 'podpisane' then raise exception 'Podpísaný dokument sa už nedá zrušiť.'; end if;
  if r.stav = 'zrusene' then return _podpis_json(r); end if;
  update podpisy set stav = 'zrusene', zrusene = now(), zrusil = auth.uid() where id = r.id returning * into r;
  update podpisy_strany set kod_hash = null, kod_plati_do = null where podpis_id = r.id;
  update pripomienky set zrusena = now() where podpis_id = r.id and hotovo is null and zrusena is null;
  perform _podpis_zapis(r.id, null, 'zrusene', null);
  -- nedokončené PDF (ešte neodoslané) sa zmaže, odoslané ostáva ako záznam
  return _podpis_json(r);
end $$;
revoke execute on function public.podpis_zrusit(bigint) from public, anon;
grant execute on function public.podpis_zrusit(bigint) to authenticated;

-- zoznam podpisov pri ponuke alebo obchode (najnovšie hore)
create or replace function public.podpisy_zoznam(p_nehnutelnost bigint default null, p_obchod bigint default null) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(_podpis_json(p) order by p.vytvorene desc), '[]'::jsonb)
  from podpisy p
  where _podpis_smie(p) and p.stav <> 'priprava'
    and ((p_nehnutelnost is not null and p.nehnutelnost_id = p_nehnutelnost) or (p_obchod is not null and p.obchod_id = p_obchod))
$$;
revoke execute on function public.podpisy_zoznam(bigint, bigint) from public, anon;
grant execute on function public.podpisy_zoznam(bigint, bigint) to authenticated;

-- jeden podpis (aj pre funkciu „podpis“ – overí, že ho volajúci smie spravovať)
create or replace function public.podpis_detail(p_id bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select _podpis_json(p) from podpisy p where p.id = p_id and _podpis_smie(p)
$$;
revoke execute on function public.podpis_detail(bigint) from public, anon;
grant execute on function public.podpis_detail(bigint) to authenticated;

-- maklér poslal odkaz sám (WhatsApp, SMS, e-mail z mobilu) – len do záznamu
create or replace function public.podpis_odkaz_poslany(p_strana bigint, p_ako text) returns void
language plpgsql security definer set search_path = public as $$
declare s podpisy_strany; r podpisy;
begin
  perform _over_aktivny();
  select * into s from podpisy_strany where id = p_strana;
  select * into r from podpisy where id = s.podpis_id;
  if not found or not _podpis_smie(r) then raise exception 'Dokument sa nenašiel.'; end if;
  perform _podpis_zapis(r.id, s.id, 'pozvanka', 'maklér: ' || left(coalesce(p_ako, ''), 40));
end $$;
revoke execute on function public.podpis_odkaz_poslany(bigint, text) from public, anon;
grant execute on function public.podpis_odkaz_poslany(bigint, text) to authenticated;

-- ---------------------------------------------------------------- stránka podpisujúceho (bez prihlásenia)
create or replace function public.podpis_info(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s podpisy_strany; r podpisy; n nehnutelnosti;
begin
  if coalesce(p_token, '') !~ '^[0-9a-f]{40,64}$' then return null; end if;
  select * into s from podpisy_strany where token = p_token;
  if not found then return null; end if;
  select * into r from podpisy where id = s.podpis_id;
  if r.stav = 'priprava' then return null; end if;
  if s.otvorene is null and r.stav = 'caka' then
    update podpisy_strany set otvorene = now() where id = s.id;
    perform _podpis_zapis(r.id, s.id, 'otvorene', null);
  end if;
  select * into n from nehnutelnosti where id = r.nehnutelnost_id;
  return jsonb_build_object(
    'stav', r.stav, 'nazov', r.nazov, 'druh', r.druh, 'sprava', r.sprava, 'subor', r.subor, 'odtlacok', r.odtlacok,
    'podpisany_subor', case when r.stav = 'podpisane' then r.podpisany_subor end, 'kod', case when r.stav = 'podpisane' then r.kod end,
    'dokoncene', r.dokoncene, 'odoslane', r.odoslane,
    'kancelaria_id', r.kancelaria_id, 'kanc', _kancelaria_verejne(r.kancelaria_id),
    'makler', coalesce((select o.makler_id from obchody o where o.id = r.obchod_id), n.makler_id, r.vytvoril),
    'ponuka', case when n.id is not null then coalesce(nullif(n.nazov, ''), concat_ws(', ', n.typ, n.obec)) end,
    'ja', jsonb_build_object('meno', s.meno, 'email', _email_skryty(s.email), 'podpisane', s.podpisane, 'overene', s.overene,
      'kod_posledny', s.kod_posledny, 'kod_plati', s.kod_plati_do is not null and s.kod_plati_do > now() and s.kod_pokusy < 5),
    'ostatni', coalesce((select jsonb_agg(jsonb_build_object('meno', x.meno, 'podpisane', x.podpisane is not null) order by x.poradie, x.id)
      from podpisy_strany x where x.podpis_id = r.id and x.id <> s.id), '[]'::jsonb));
end $$;
revoke execute on function public.podpis_info(text) from public;
grant execute on function public.podpis_info(text) to anon, authenticated;

-- uloženie kódu z funkcie „podpis“ (len service role): obmedzenie 1 kód za minútu a 8 kódov za deň
create or replace function public._podpis_kod_ulozit(p_token text, p_hash text, p_ip text, p_zariadenie text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s podpisy_strany; r podpisy;
begin
  select * into s from podpisy_strany where token = p_token for update;
  if not found then return jsonb_build_object('chyba', 'Odkaz nie je platný.'); end if;
  select * into r from podpisy where id = s.podpis_id;
  if r.stav <> 'caka' then return jsonb_build_object('chyba', case when r.stav = 'podpisane' then 'Dokument je už podpísaný.' else 'Podpisovanie bolo zrušené – ozvite sa maklérovi.' end); end if;
  if s.podpisane is not null then return jsonb_build_object('chyba', 'Dokument ste už podpísali.'); end if;
  if s.kod_posledny > now() - interval '60 seconds' then
    return jsonb_build_object('chyba', 'Kód sme poslali pred chvíľou – skontrolujte e-mail (aj priečinok Spam). Nový môžete poslať o minútu.');
  end if;
  if s.kod_posledny > now() - interval '1 day' and s.kod_pocet >= 8 then
    return jsonb_build_object('chyba', 'Dnes sme už poslali priveľa kódov. Skúste to zajtra alebo sa ozvite maklérovi.');
  end if;
  update podpisy_strany set kod_hash = p_hash, kod_plati_do = now() + interval '15 minutes', kod_pokusy = 0,
    kod_pocet = case when kod_posledny > now() - interval '1 day' then kod_pocet + 1 else 1 end, kod_posledny = now()
  where id = s.id;
  insert into podpisy_zaznam (podpis_id, strana_id, udalost, ip, zariadenie, detail)
  values (r.id, s.id, 'kod', left(p_ip, 100), left(p_zariadenie, 300), 'na ' || _email_skryty(s.email));
  return jsonb_build_object('ok', true, 'email', s.email, 'email_skryty', _email_skryty(s.email), 'meno', s.meno, 'nazov', r.nazov,
    'kanc', _kancelaria_verejne(r.kancelaria_id));
end $$;
revoke execute on function public._podpis_kod_ulozit(text, text, text, text) from public, anon, authenticated;
grant execute on function public._podpis_kod_ulozit(text, text, text, text) to service_role;

-- podpis: overí kód, uloží podpis; vráti {ok, vsetci} alebo {chyba}
create or replace function public.podpis_podpisat(p_token text, p_kod text, p_podpis text, p_suhlas boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s podpisy_strany; r podpisy; v_zostava int; v_kto uuid; v_txt text;
begin
  if coalesce(p_token, '') !~ '^[0-9a-f]{40,64}$' then return jsonb_build_object('chyba', 'Odkaz nie je platný.'); end if;
  select * into s from podpisy_strany where token = p_token for update;
  if not found then return jsonb_build_object('chyba', 'Odkaz nie je platný.'); end if;
  select * into r from podpisy where id = s.podpis_id for update;
  if r.stav <> 'caka' then return jsonb_build_object('chyba', case when r.stav = 'podpisane' then 'Dokument je už podpísaný.' else 'Podpisovanie bolo zrušené – ozvite sa maklérovi.' end); end if;
  if s.podpisane is not null then return jsonb_build_object('chyba', 'Dokument ste už podpísali.'); end if;
  if not coalesce(p_suhlas, false) then return jsonb_build_object('chyba', 'Potvrďte, že ste si dokument prečítali a súhlasíte s ním.'); end if;
  if coalesce(p_podpis, '') !~ '^data:image/png;base64,[A-Za-z0-9+/=]+$' or length(p_podpis) > 300000 or length(p_podpis) < 200 then
    return jsonb_build_object('chyba', 'Podpíšte sa prstom do rámčeka.');
  end if;
  if s.kod_hash is null or s.kod_plati_do is null then return jsonb_build_object('chyba', 'Najprv si nechajte poslať overovací kód na e-mail.'); end if;
  if s.kod_pokusy >= 5 then return jsonb_build_object('chyba', 'Kód ste zadali zle priveľakrát. Nechajte si poslať nový.'); end if;
  if s.kod_plati_do < now() then return jsonb_build_object('chyba', 'Kód už neplatí (platí 15 minút). Nechajte si poslať nový.'); end if;
  if encode(extensions.digest(p_token || ':' || regexp_replace(coalesce(p_kod, ''), '\D', '', 'g'), 'sha256'), 'hex') <> s.kod_hash then
    update podpisy_strany set kod_pokusy = kod_pokusy + 1 where id = s.id;
    perform _podpis_zapis(r.id, s.id, 'zly_kod', null);
    return jsonb_build_object('chyba', case when s.kod_pokusy + 1 >= 5 then 'Kód nie je správny. Nechajte si poslať nový.'
      else 'Kód nie je správny – skontrolujte ho v e-maile (zostáva ' || (4 - s.kod_pokusy) || ' pokusov).' end);
  end if;
  update podpisy_strany set overene = now(), podpis = p_podpis, podpisane = now(), ip = _volajuci_ip(), zariadenie = _volajuci_zariadenie(),
    kod_hash = null, kod_plati_do = null
  where id = s.id;
  perform _podpis_zapis(r.id, s.id, 'overene', 'kód z e-mailu ' || _email_skryty(s.email));
  perform _podpis_zapis(r.id, s.id, 'podpisane', null);
  select count(*) into v_zostava from podpisy_strany where podpis_id = r.id and podpisane is null;

  -- zvonček: maklér, ktorý dokument poslal (a maklér ponuky / obchodu, ak je to niekto iný)
  v_txt := '✍️ ' || s.meno || ' podpísal(a) „' || left(r.nazov, 80) || '“' ||
    case when v_zostava = 0 then ' – podpísali všetci, podpísané PDF príde e-mailom.' else ' – ešte ' || v_zostava || ' z ' || (select count(*) from podpisy_strany where podpis_id = r.id) || ' nepodpísali.' end;
  for v_kto in select distinct k from (select r.vytvoril as k
      union select n.makler_id from nehnutelnosti n where n.id = r.nehnutelnost_id
      union select o.makler_id from obchody o where o.id = r.obchod_id) x
    where k is not null and exists (select 1 from makleri m where m.id = x.k and m.aktivny and m.kancelaria_id = r.kancelaria_id) loop
    insert into pripomienky (makler_id, nehnutelnost_id, obchod_id, podpis_id, cas, poznamka, druh, kancelaria_id)
    values (v_kto, r.nehnutelnost_id, r.obchod_id, r.id, now(), v_txt, 'pripomienka', r.kancelaria_id);
  end loop;
  return jsonb_build_object('ok', true, 'vsetci', v_zostava = 0);
end $$;
revoke execute on function public.podpis_podpisat(text, text, text, boolean) from public;
grant execute on function public.podpis_podpisat(text, text, text, boolean) to anon, authenticated;

-- ---------------------------------------------------------------- dokončenie (len funkcia „podpis“ so service role)
-- podklady na podpísané PDF
create or replace function public._podpis_na_dokoncenie(p_id bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select to_jsonb(p) || jsonb_build_object(
    'kanc', _kancelaria_verejne(p.kancelaria_id),
    'strany', (select jsonb_agg(to_jsonb(s) - 'kod_hash' order by s.poradie, s.id) from podpisy_strany s where s.podpis_id = p.id),
    'zaznam', (select jsonb_agg(jsonb_build_object('cas', z.cas, 'udalost', z.udalost, 'strana_id', z.strana_id, 'ip', z.ip, 'detail', z.detail) order by z.cas, z.id)
                 from podpisy_zaznam z where z.podpis_id = p.id),
    'makler', (select jsonb_build_object('meno', m.meno, 'email', m.email, 'telefon', m.telefon) from makleri m
                where m.id = coalesce((select o.makler_id from obchody o where o.id = p.obchod_id), (select n.makler_id from nehnutelnosti n where n.id = p.nehnutelnost_id), p.vytvoril)),
    'ponuka_makler', (select n.makler_id from nehnutelnosti n where n.id = p.nehnutelnost_id),
    'vsetci', not exists (select 1 from podpisy_strany s where s.podpis_id = p.id and s.podpisane is null))
  from podpisy p where p.id = p_id
$$;
revoke execute on function public._podpis_na_dokoncenie(bigint) from public, anon, authenticated;
grant execute on function public._podpis_na_dokoncenie(bigint) to service_role;

-- podpisy, ktoré podpísali všetci, ale PDF ešte nie je hotové (pre plánovač)
create or replace function public._podpisy_na_dokoncenie() returns setof bigint
language sql stable security definer set search_path = public as $$
  select p.id from podpisy p
  where p.stav = 'caka' and p.pokusy_dokoncit < 12 and (p.dokoncuje is null or p.dokoncuje < now() - interval '5 minutes')
    and not exists (select 1 from podpisy_strany s where s.podpis_id = p.id and s.podpisane is null)
  order by p.id limit 5
$$;
revoke execute on function public._podpisy_na_dokoncenie() from public, anon, authenticated;
grant execute on function public._podpisy_na_dokoncenie() to service_role;

-- zámok: PDF skladá vždy len jedno volanie (stránka aj plánovač naraz); po 5 minútach sa uvoľní
create or replace function public._podpis_zamok(p_id bigint) returns boolean
language sql security definer set search_path = public as $$
  with z as (update podpisy set dokoncuje = now() where id = p_id and stav = 'caka'
               and (dokoncuje is null or dokoncuje < now() - interval '5 minutes')
               and not exists (select 1 from podpisy_strany s where s.podpis_id = p_id and s.podpisane is null)
             returning 1)
  select exists (select 1 from z)
$$;
revoke execute on function public._podpis_zamok(bigint) from public, anon, authenticated;
grant execute on function public._podpis_zamok(bigint) to service_role;

create or replace function public._podpis_chyba(p_id bigint, p_chyba text) returns void
language sql security definer set search_path = public as $$
  update podpisy set chyba = left(p_chyba, 500), pokusy_dokoncit = pokusy_dokoncit + 1, dokoncuje = null where id = p_id and stav = 'caka'
$$;
revoke execute on function public._podpis_chyba(bigint, text) from public, anon, authenticated;
grant execute on function public._podpis_chyba(bigint, text) to service_role;

create or replace function public._podpis_pripraveny(p_id bigint, p_odtlacok text, p_velkost int, p_stran int) returns void
language sql security definer set search_path = public as $$
  update podpisy set odtlacok = coalesce(odtlacok, p_odtlacok), velkost = coalesce(velkost, p_velkost), stran = coalesce(stran, p_stran) where id = p_id
$$;
revoke execute on function public._podpis_pripraveny(bigint, text, int, int) from public, anon, authenticated;
grant execute on function public._podpis_pripraveny(bigint, text, int, int) to service_role;

create or replace function public._podpis_pozvanka(p_strana bigint, p_detail text) returns void
language plpgsql security definer set search_path = public as $$
declare s podpisy_strany;
begin
  update podpisy_strany set pozvanka_odoslana = now() where id = p_strana returning * into s;
  if found then insert into podpisy_zaznam (podpis_id, strana_id, udalost, detail) values (s.podpis_id, s.id, 'pozvanka', left(p_detail, 300)); end if;
end $$;
revoke execute on function public._podpis_pozvanka(bigint, text) from public, anon, authenticated;
grant execute on function public._podpis_pozvanka(bigint, text) to service_role;

-- hotové podpísané PDF: zapíše ho, pripojí k ponuke / obchodu a dá vedieť maklérovi
-- p: {subor, odtlacok, odtlacok_povodny, stran, velkost, ponuka_cesta, obchod_cesta}
create or replace function public._podpis_dokoncene(p_id bigint, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r podpisy; v_pripojene jsonb := '{}'; v_doc jsonb; v_kto uuid; i nehnutelnosti_interne; o obchody;
begin
  select * into r from podpisy where id = p_id for update;
  if not found then return null; end if;
  if r.stav = 'podpisane' then return to_jsonb(r); end if;
  if r.stav <> 'caka' or exists (select 1 from podpisy_strany s where s.podpis_id = r.id and s.podpisane is null) then raise exception 'Dokument ešte nepodpísali všetci.'; end if;

  if r.nehnutelnost_id is not null and coalesce(p->>'ponuka_cesta', '') <> '' then
    v_doc := jsonb_build_object('cesta', p->>'ponuka_cesta', 'nazov', left('✍️ ' || r.nazov || ' (podpísané).pdf', 120), 'druh', case when r.druh = 'sprostredkovanie' then 'dohoda' else 'ine' end, 'podpis_id', r.id);
    select * into i from nehnutelnosti_interne where nehnutelnost_id = r.nehnutelnost_id for update;
    if found then
      if jsonb_array_length(coalesce(i.dokumenty, '[]')) < 40 then
        update nehnutelnosti_interne set dokumenty = coalesce(dokumenty, '[]'::jsonb) || jsonb_build_array(v_doc),
          zmluva = case when r.druh = 'sprostredkovanie' then true else zmluva end,
          zmluva_od = case when r.druh = 'sprostredkovanie' and zmluva_od is null then current_date else zmluva_od end
        where nehnutelnost_id = r.nehnutelnost_id;
        v_pripojene := v_pripojene || jsonb_build_object('ponuka', p->>'ponuka_cesta');
      end if;
    else
      insert into nehnutelnosti_interne (nehnutelnost_id, kancelaria_id, dokumenty, zmluva, zmluva_od)
      values (r.nehnutelnost_id, r.kancelaria_id, jsonb_build_array(v_doc), r.druh = 'sprostredkovanie', case when r.druh = 'sprostredkovanie' then current_date end);
      v_pripojene := v_pripojene || jsonb_build_object('ponuka', p->>'ponuka_cesta');
    end if;
  end if;

  if r.obchod_id is not null and coalesce(p->>'obchod_cesta', '') <> '' then
    select * into o from obchody where id = r.obchod_id for update;
    if found and jsonb_array_length(coalesce(o.dokumenty, '[]')) < 20 and length(coalesce(o.dokumenty, '[]')::text) < 7700 then
      update obchody set dokumenty = coalesce(dokumenty, '[]'::jsonb) || jsonb_build_array(jsonb_build_object('cesta', p->>'obchod_cesta',
          'nazov', left('✍️ ' || r.nazov || ' (podpísané).pdf', 120), 'druh', r.druh)),
        sprostredkovanie = case when r.druh = 'sprostredkovanie' then true else sprostredkovanie end,
        rezervacna = case when r.druh = 'rezervacna' then true else rezervacna end,
        rezervacna_datum = case when r.druh = 'rezervacna' and rezervacna_datum is null then current_date else rezervacna_datum end,
        upravene = now()
      where id = o.id;
      v_pripojene := v_pripojene || jsonb_build_object('obchod', p->>'obchod_cesta');
    end if;
  end if;

  update podpisy set stav = 'podpisane', dokoncene = now(), chyba = null, dokoncuje = null,
    podpisany_subor = p->>'subor', podpisany_odtlacok = nullif(p->>'odtlacok', ''),
    odtlacok = coalesce(odtlacok, nullif(p->>'odtlacok_povodny', '')),
    stran = coalesce(stran, nullif(p->>'stran', '')::int), velkost = coalesce(velkost, nullif(p->>'velkost', '')::int),
    pripojene = v_pripojene
  where id = r.id returning * into r;
  insert into podpisy_zaznam (podpis_id, udalost, detail) values (r.id, 'dokoncene', 'podpísané PDF ' || coalesce(r.podpisany_odtlacok, ''));
  update pripomienky set hotovo = now() where podpis_id = r.id and hotovo is null and zrusena is null;
  for v_kto in select distinct k from (select r.vytvoril as k
      union select n.makler_id from nehnutelnosti n where n.id = r.nehnutelnost_id
      union select o2.makler_id from obchody o2 where o2.id = r.obchod_id) x
    where k is not null and exists (select 1 from makleri m where m.id = x.k and m.aktivny and m.kancelaria_id = r.kancelaria_id) loop
    insert into pripomienky (makler_id, nehnutelnost_id, obchod_id, podpis_id, cas, poznamka, druh, kancelaria_id)
    values (v_kto, r.nehnutelnost_id, r.obchod_id, r.id, now(),
      '✅ „' || left(r.nazov, 80) || '“ podpísali všetci. Podpísané PDF je ' ||
      case when v_pripojene ? 'ponuka' and v_pripojene ? 'obchod' then 'pri ponuke aj pri obchode' when v_pripojene ? 'obchod' then 'pri obchode' when v_pripojene ? 'ponuka' then 'v dokumentoch ponuky' else 'v podpisoch na diaľku' end || '.',
      'pripomienka', r.kancelaria_id);
  end loop;
  return to_jsonb(r);
end $$;
revoke execute on function public._podpis_dokoncene(bigint, jsonb) from public, anon, authenticated;
grant execute on function public._podpis_dokoncene(bigint, jsonb) to service_role;

create or replace function public._podpis_pdf_odoslane(p_id bigint, p_detail text) returns void
language sql security definer set search_path = public as $$
  insert into podpisy_zaznam (podpis_id, udalost, detail) values (p_id, 'odoslane_pdf', left(p_detail, 300))
$$;
revoke execute on function public._podpis_pdf_odoslane(bigint, text) from public, anon, authenticated;
grant execute on function public._podpis_pdf_odoslane(bigint, text) to service_role;

-- overenie pravosti podľa kódu z podpísaného PDF (verejné, bez osobných údajov okrem iniciál)
create or replace function public.podpis_overit(p_kod text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('nazov', p.nazov, 'dokoncene', p.dokoncene, 'odtlacok', p.podpisany_odtlacok, 'odtlacok_povodny', p.odtlacok,
    'kanc', _kancelaria_verejne(p.kancelaria_id), 'kancelaria_id', p.kancelaria_id,
    'strany', (select jsonb_agg(jsonb_build_object('iniciály', (select string_agg(left(w, 1) || '.', ' ') from unnest(string_to_array(s.meno, ' ')) w where w <> ''),
        'podpisane', s.podpisane) order by s.poradie, s.id) from podpisy_strany s where s.podpis_id = p.id))
  from podpisy p
  where p.kod = upper(regexp_replace(coalesce(p_kod, ''), '[^A-Za-z0-9]', '', 'g')) and p.stav = 'podpisane'
$$;
revoke execute on function public.podpis_overit(text) from public;
grant execute on function public.podpis_overit(text) to anon, authenticated;

-- ---------------------------------------------------------------- súbory
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('podpisy', 'podpisy', false, 15728640, array['application/pdf'])
on conflict (id) do nothing;

-- čítať: ktokoľvek s kľúčom dokumentu (je v ceste); nahrať: len dokument.pdf, kým je v príprave, a len ten, kto ho smie spravovať
create or replace function public._podpis_subor(p_name text, p_zapis boolean) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare f text[] := storage.foldername(p_name); r podpisy;
begin
  if coalesce(array_length(f, 1), 0) <> 2 or f[1] !~ '^\d{1,18}$' or f[2] !~ '^[0-9a-f]{40,64}$' or position('..' in p_name) > 0 then return false; end if;
  select * into r from podpisy where token = f[2] and kancelaria_id = f[1]::bigint;
  if not found then return false; end if;
  if not p_zapis then return r.stav <> 'priprava' or (auth.uid() is not null and _podpis_smie(r)); end if;
  return auth.uid() is not null and r.stav = 'priprava' and p_name = r.subor and _podpis_smie(r);
end $$;
revoke execute on function public._podpis_subor(text, boolean) from public;
grant execute on function public._podpis_subor(text, boolean) to anon, authenticated;

drop policy if exists podpisy_subory_nahrat on storage.objects;
create policy podpisy_subory_nahrat on storage.objects for insert to authenticated
  with check (bucket_id = 'podpisy' and public._podpis_subor(name, true));
drop policy if exists podpisy_subory_citat on storage.objects;
create policy podpisy_subory_citat on storage.objects for select to anon, authenticated
  using (bucket_id = 'podpisy' and public._podpis_subor(name, false));
drop policy if exists podpisy_subory_zmazat on storage.objects;
create policy podpisy_subory_zmazat on storage.objects for delete to authenticated
  using (bucket_id = 'podpisy' and public._podpis_subor(name, true));

-- ---------------------------------------------------------------- plánovač: dokončiť podpísané (ak to stránka nestihla)
create or replace function public._podpisy_dokoncit_cron() returns void
language plpgsql security definer set search_path = public as $$
declare v_kluc text;
begin
  if not exists (select 1 from podpisy p where p.stav = 'caka' and p.pokusy_dokoncit < 12
                 and not exists (select 1 from podpisy_strany s where s.podpis_id = p.id and s.podpisane is null)
                 and (select max(s.podpisane) from podpisy_strany s where s.podpis_id = p.id) < now() - interval '3 minutes') then
    return;
  end if;
  select decrypted_secret into v_kluc from vault.decrypted_secrets where name = 'pripomienky_kluc';
  if v_kluc is null then return; end if;
  perform net.http_post(
    url := 'https://uwxziqapghlyktwpipjd.supabase.co/functions/v1/podpis?forceFunctionRegion=eu-central-1',
    body := '{"akcia":"cron"}'::jsonb,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-kluc', v_kluc),
    timeout_milliseconds := 60000);
end $$;
revoke execute on function public._podpisy_dokoncit_cron() from public, anon, authenticated;

do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'podpisy-dokoncit';
    perform cron.schedule('podpisy-dokoncit', '*/5 * * * *', 'select public._podpisy_dokoncit_cron()');
  end if;
end $$;
