-- =====================================================================
-- 189: Overenie – „Ozvite sa mi“ pri overenom maklérovi, podnet (nahlásiť problém),
--      automatická odpoveď žiadateľovi s textom zo správy, odkaz na stiahnutie pečate
-- =====================================================================

-- ---------------------------------------------------------------- A) „Chcem, aby sa mi ozval“ – kontakt overenému maklérovi
create or replace function public.portal_kontakt_makler(p_makler uuid, p_meno text, p_kontakt text, p_co text default null,
                                                        p_overenie jsonb default null) returns text
language plpgsql security definer set search_path = public as $$
declare
  v_meno text := nullif(left(btrim(regexp_replace(coalesce(p_meno, ''), '\s+', ' ', 'g')), 80), '');
  v_kontakt text := left(btrim(coalesce(p_kontakt, '')), 120);
  v_co text := left(btrim(coalesce(p_co, '')), 1500);
  v_odkial text := _klient_odtlacok();
  v_id bigint; v_pv bigint;
begin
  if coalesce(p_overenie->>'med', '') <> '' then return 'ok'; end if;
  perform _portal_overenie('portal-ozvat', 'ozvat', p_overenie);
  select p.id into v_pv from preverenia p join makleri m on m.id = p.makler_id and m.aktivny
   where p.druh = 'makler' and p.makler_id = p_makler and _preverenie_na_portali(p);
  if v_pv is null then raise exception 'Tomuto maklérovi sa teraz nedá napísať. Skúste mu zavolať.' using errcode = '22023'; end if;
  if v_meno is null then raise exception 'Napíšte svoje meno.' using errcode = '22023'; end if;
  if length(v_kontakt) < 5 then raise exception 'Doplňte telefón alebo e-mail.' using errcode = '22023'; end if;
  if v_kontakt ~ '^[A-Za-z0-9._%+-]+@[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*\.[A-Za-z]{2,}$' then v_kontakt := lower(v_kontakt);
  elsif position('@' in v_kontakt) > 0 then raise exception 'Skontrolujte e-mailovú adresu.' using errcode = '22023';
  else
    v_kontakt := _tel_norm(v_kontakt);
    if v_kontakt is null then raise exception 'Skontrolujte telefón alebo e-mail.' using errcode = '22023'; end if;
  end if;

  perform pg_advisory_xact_lock(918275, hashtext(p_makler::text));
  if v_odkial is not null and (select count(*) from web_kontakty where odkial = v_odkial and vytvorene > now() - interval '1 hour') >= 6 then
    raise exception 'Príliš veľa správ naraz. Skúste to o chvíľu.' using errcode = '54000';
  end if;
  if (select count(*) from web_kontakty where portal and makler_id = p_makler and nehnutelnost_id is null and vytvorene > now() - interval '1 hour') >= 20 then
    raise exception 'Príliš veľa správ naraz. Skúste to o chvíľu.' using errcode = '54000';
  end if;

  insert into web_kontakty (web_id, makler_id, zdroj, meno, kontakt, co, odkial, portal)
  values (null, p_makler, 'callback', v_meno, v_kontakt, left(concat_ws('. ', 'Chce, aby ste sa mu ozvali (pečať Overený maklér)', nullif(v_co, '')), 1500), v_odkial, true)
  returning id into v_id;
  insert into pripomienky (makler_id, cas, poznamka, druh, web_kontakt_id)
  values (p_makler, now(), left('Nový kontakt z Týpkových nehnuteľností – chce, aby ste sa ozvali: ' || v_meno || ', ' || v_kontakt ||
          case when v_co <> '' then '. ' || v_co else '' end, 500), 'web', v_id);
  update push_fronta set titul = '💬 Ozvite sa klientovi – Týpkove nehnuteľnosti'
   where odoslane is null and tag in (select 'typek-kontakt-' || id from pripomienky where web_kontakt_id = v_id);
  insert into preverenia_statistika (preverenie_id, den, kontakty) values (v_pv, current_date, 1)
  on conflict (preverenie_id, den) do update set kontakty = least(preverenia_statistika.kontakty + 1, 100000);
  return 'ok';
end $$;
revoke execute on function public.portal_kontakt_makler(uuid, text, text, text, jsonb) from public;
grant execute on function public.portal_kontakt_makler(uuid, text, text, text, jsonb) to anon, authenticated;

-- ---------------------------------------------------------------- B) podnet k overenému (nahlásiť problém)
create table if not exists public.preverenia_podnety (
  id bigint generated always as identity primary key,
  preverenie_id bigint not null references public.preverenia(id) on delete cascade,
  sprava text not null check (length(sprava) between 10 and 2000),
  kontakt text check (kontakt is null or length(kontakt) <= 160),
  vytvorene timestamptz not null default now(),
  vybavene timestamptz
);
alter table public.preverenia_podnety enable row level security;
revoke all on public.preverenia_podnety from anon, authenticated;
grant select, update, delete on public.preverenia_podnety to authenticated;
drop policy if exists preverenia_podnety_spravca on public.preverenia_podnety;
create policy preverenia_podnety_spravca on public.preverenia_podnety for all to authenticated
  using (public.je_hlavny_spravca()) with check (public.je_hlavny_spravca());

create or replace function public.portal_pv_podnet(p_kluc text, p_sprava text, p_kontakt text default null, p_overenie jsonb default null) returns text
language plpgsql security definer set search_path = public as $$
declare
  v_sprava text := left(btrim(coalesce(p_sprava, '')), 2000);
  v_kontakt text := nullif(left(btrim(coalesce(p_kontakt, '')), 160), '');
  v_pv preverenia; v_komu uuid;
begin
  if coalesce(p_overenie->>'med', '') <> '' then return 'ok'; end if;
  perform _portal_overenie('portal-podnet', 'podnet', p_overenie);
  if p_kluc ~ '^m:[0-9a-f-]{36}$' then
    select p.* into v_pv from preverenia p where p.druh = 'makler' and p.makler_id = substr(p_kluc, 3)::uuid and _preverenie_na_portali(p);
  elsif p_kluc like 'k:%' and length(p_kluc) <= 80 then
    select p.* into v_pv from preverenia p join kancelarie k on k.id = p.kancelaria_id
     where p.druh = 'kancelaria' and k.slug = substr(p_kluc, 3) and _preverenie_na_portali(p);
  end if;
  if v_pv.id is null then raise exception 'Podnet sa nepodarilo priradiť. Napíšte nám prosím na info@realitnytypek.sk.' using errcode = '22023'; end if;
  if length(v_sprava) < 10 then raise exception 'Napíšte prosím, čo sa stalo (aspoň pár slov).' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(918277, 1);
  if (select count(*) from preverenia_podnety where vytvorene > now() - interval '1 hour') >= 15 then
    raise exception 'Príliš veľa správ naraz. Skúste to o chvíľu.' using errcode = '54000';
  end if;
  insert into preverenia_podnety (preverenie_id, sprava, kontakt) values (v_pv.id, v_sprava, v_kontakt);
  v_komu := _preverenia_spravca();
  if v_komu is not null then
    insert into pripomienky (makler_id, cas, poznamka, druh)
    values (v_komu, now(), left('⚠️ Podnet k pečati – ' || v_pv.nazov || ': ' || v_sprava || coalesce(' (kontakt: ' || v_kontakt || ')', ''), 500), 'pripomienka');
  end if;
  return 'ok';
end $$;
revoke execute on function public.portal_pv_podnet(text, text, text, jsonb) from public;
grant execute on function public.portal_pv_podnet(text, text, text, jsonb) to anon, authenticated;

-- ---------------------------------------------------------------- C) automatická odpoveď žiadateľovi o overenie (text sa upravuje v správe)
alter table public.preverenia add column if not exists odpoved_odoslana timestamptz;
-- staršie žiadosti odpoveď dodatočne nedostanú
update public.preverenia set odpoved_odoslana = now() where odpoved_odoslana is null;

insert into nastavenia (kluc, hodnota) values
 ('preverenia_odpoved_zapnuta', 'true'),
 ('preverenia_odpoved_predmet', 'Vaša žiadosť o overenie – Týpkove nehnuteľnosti'),
 ('preverenia_odpoved_text', E'Dobrý deň {meno},\n\nďakujeme za žiadosť o pečať Overený maklér / Overená kancelária na portáli Týpkove nehnuteľnosti. Ozveme sa vám do 2 pracovných dní a dohodneme si krátky videohovor.\n\nČo si prosím pripravte:\n- oprávnenie na realitnú činnosť (živnosť, obchodný register alebo zmluva s kanceláriou),\n- 2 až 3 zmluvy z posledného roka so začiernenými údajmi klientov,\n- odkaz na vaše recenzie na Googli, ak ich máte.\n\nČo overením získate:\n- pečať pri mene, na ponukách a na vašom webe,\n- miesto medzi prvými v zozname maklérov a na mape overených,\n- kartu s vašimi overenými výhodami, ktorú kupujúci vidia hneď.\n\nCena pečate na rok: realitná kancelária 149 €, maklér 79 €, maklér overenej kancelárie 49 €. Platí sa až po úspešnom overení.\n\nS pozdravom\nRealitný týpek\ninfo@realitnytypek.sk')
on conflict (kluc) do nothing;

create or replace function public.preverenia_odpoved() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not je_hlavny_spravca() then raise exception 'Len pre hlavného správcu.'; end if;
  return jsonb_build_object(
    'zapnuta', coalesce((select hodnota = 'true' from nastavenia where kluc = 'preverenia_odpoved_zapnuta'), false),
    'predmet', coalesce((select hodnota from nastavenia where kluc = 'preverenia_odpoved_predmet'), ''),
    'text', coalesce((select hodnota from nastavenia where kluc = 'preverenia_odpoved_text'), ''));
end $$;
create or replace function public.preverenia_odpoved_nastav(p_zapnuta boolean, p_predmet text, p_text text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_predmet text := left(btrim(coalesce(p_predmet, '')), 150); v_text text := left(btrim(coalesce(p_text, '')), 6000);
begin
  if not je_hlavny_spravca() then raise exception 'Len pre hlavného správcu.'; end if;
  if coalesce(p_zapnuta, false) and (length(v_predmet) < 3 or length(v_text) < 20) then raise exception 'Doplň predmet a text odpovede.'; end if;
  insert into nastavenia (kluc, hodnota) values ('preverenia_odpoved_zapnuta', case when coalesce(p_zapnuta, false) then 'true' else 'false' end),
    ('preverenia_odpoved_predmet', v_predmet), ('preverenia_odpoved_text', v_text)
  on conflict (kluc) do update set hodnota = excluded.hodnota;
  return preverenia_odpoved();
end $$;
revoke all on function public.preverenia_odpoved(), public.preverenia_odpoved_nastav(boolean, text, text) from public, anon;
grant execute on function public.preverenia_odpoved(), public.preverenia_odpoved_nastav(boolean, text, text) to authenticated;

-- pre funkciu, ktorá posiela e-maily: zaberie čakajúce žiadosti (aby odpoveď neodišla dvakrát) a vráti ich s textom
create or replace function public._preverenia_odpovede(p_limit int default 10) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_zap boolean := coalesce((select hodnota = 'true' from nastavenia where kluc = 'preverenia_odpoved_zapnuta'), false); v jsonb;
begin
  with c as (
    update preverenia p set odpoved_odoslana = now()
     where p.id in (select id from preverenia where odpoved_odoslana is null and zdroj = 'formulár na portáli' order by id limit greatest(1, least(coalesce(p_limit, 10), 50)) for update skip locked)
    returning p.id, p.nazov, p.email, p.druh)
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'meno', c.nazov, 'email', c.email, 'druh', c.druh)), '[]'::jsonb) into v
  from c where v_zap and c.email is not null;
  return jsonb_build_object('zoznam', v,
    'predmet', (select hodnota from nastavenia where kluc = 'preverenia_odpoved_predmet'),
    'text', (select hodnota from nastavenia where kluc = 'preverenia_odpoved_text'));
end $$;
revoke all on function public._preverenia_odpovede(int) from public, anon, authenticated;
grant execute on function public._preverenia_odpovede(int) to service_role;

-- ---------------------------------------------------------------- D) odkaz na stiahnutie pečate (posiela sa po zaplatení)
alter table public.preverenia add column if not exists pecat_token text;
update public.preverenia set pecat_token = replace(gen_random_uuid()::text, '-', '') || substr(replace(gen_random_uuid()::text, '-', ''), 1, 8) where pecat_token is null;
alter table public.preverenia alter column pecat_token set default (replace(gen_random_uuid()::text, '-', '') || substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
create unique index if not exists preverenia_pecat_token on public.preverenia (pecat_token);

create or replace function public.portal_pecat(p_token text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_strip_nulls(jsonb_build_object('druh', p.druh, 'nazov', p.nazov, 'do', p.platne_do,
    'zena', case when p.druh = 'makler' and (case p.udaje->>'pohlavie' when 'z' then true when 'm' then false
                                              else btrim(split_part(p.nazov, ',', 1)) ~* '(ová|á)$' end) then true end))
  from preverenia p
  where p_token ~ '^[0-9a-f]{40}$' and p.pecat_token = p_token and p.stav = 'aktivne' and p.platne_do >= current_date
$$;
revoke execute on function public.portal_pecat(text) from public;
grant execute on function public.portal_pecat(text) to anon, authenticated;

-- ---------------------------------------------------------------- E) koncept webu: roky praxe v textoch podľa overenia (16 → 15)
update weby set koncept = replace(koncept::text, '16 rokov', '15 rokov')::jsonb
 where adresa = 'martin-augustinak' and koncept::text like '%16 rokov%';
