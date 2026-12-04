-- Uvoľnenie vymaže „Nedvíha“ (4. 12. 2026, používateľ: „ak dám uvoľniť, tak vymaž, že nedvíha“):
--  • Keď maklér (alebo administrátor) inzerát ručne uvoľní – tlačidlom Uvoľniť alebo Presunúť na → voľný – a posledný
--    výsledok hovoru je „Nedvíha“, karta sa vráti do stavu „Voľný – nikto nevolal“: zmaže sa výsledok, poznámka, čas
--    a počet hovorov aj označenie SMS/email, ktoré k pokusu patrili. Kolega, ktorý inzerát prevezme, začína odznova.
--  • Pri každom ručnom uvoľnení sa zrušia pripomienky „Skús znova zavolať“ k inzerátu – maklér ho už nerieši.
--  • História ostáva: hovory sú naďalej v aktivitách (História inzerátu, Výkon, predávajúci v Klientoch).
--  • SMS/email sa dá odkliknúť len po hovore, ktorý je zapísaný na karte (prevzatia.posledny_hovor za 30 dní) – rovnaké
--    pravidlo ako tlačidlá v aplikácii. Vymazaný pokus preto ďalšiemu maklérovi SMS neodomkne, musí sám zavolať.
--  • Počítanie pokusov „Nedvíha“ (text pripomienky „2. pokus“) začne po vymazaní znova od 1.
--  • Automatické uvoľnenie po 24 hodinách sa nemení.

create or replace function public._uvolnenie_vymaz_nedviha(p_inzerat text, p_k bigint) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  update pripomienky set zrusena = now()
   where inzerat_id = p_inzerat and kancelaria_id = p_k and druh = 'volat' and hotovo is null and zrusena is null;
  update prevzatia set posledny_vysledok = null, posledna_poznamka = null, posledny_hovor = null, pocet_hovorov = 0,
         sms = null, sms_kto = null, email = null, email_kto = null
   where inzerat_id = p_inzerat and kancelaria_id = p_k and posledny_vysledok = 'Nedvíha';
  return found;
end $$;
revoke execute on function public._uvolnenie_vymaz_nedviha(text, bigint) from public, anon, authenticated;

create or replace function public.uvolnit(p_inzerat text)
 returns void language plpgsql security definer set search_path = public as $$
declare v_majitel uuid; k bigint := aktivna_kancelaria(); v_vymazane boolean;
begin
  perform _over_aktivny();
  select makler_id into v_majitel from prevzatia where inzerat_id = p_inzerat and kancelaria_id = k for update;
  if v_majitel is null then return; end if;
  if v_majitel <> auth.uid() and not ja_admin() then
    raise exception 'Uvoľniť môže len %, alebo administrátor.', _meno(v_majitel);
  end if;
  update prevzatia set makler_id = null, prevzate = null, upravene = now() where inzerat_id = p_inzerat and kancelaria_id = k;
  v_vymazane := _uvolnenie_vymaz_nedviha(p_inzerat, k);
  insert into aktivity (inzerat_id, makler_id, typ, poznamka, kancelaria_id)
    values (p_inzerat, auth.uid(), 'uvolnenie', 'od: ' || _meno(v_majitel) || case when v_vymazane then ' · Nedvíha vymazané' else '' end, k);
end $$;

create or replace function public.presunut(p_inzerat text, p_makler uuid)
 returns void language plpgsql security definer set search_path = public as $$
declare v_povodny uuid; k bigint := aktivna_kancelaria(); v_vymazane boolean := false;
begin
  perform _over_admin();
  if p_makler is not null and not exists (select 1 from makleri where id = p_makler and aktivny and kancelaria_id = k) then
    raise exception 'Maklér neexistuje alebo nie je aktívny.';
  end if;
  insert into prevzatia (inzerat_id, kancelaria_id) values (p_inzerat, k) on conflict do nothing;
  select makler_id into v_povodny from prevzatia where inzerat_id = p_inzerat and kancelaria_id = k for update;
  update prevzatia set makler_id = p_makler, prevzate = case when p_makler is null then null else now() end,
    upravene = now() where inzerat_id = p_inzerat and kancelaria_id = k;
  -- presun na „voľný“ je uvoľnenie → Nedvíha sa vymaže ako pri tlačidle Uvoľniť
  if p_makler is null and v_povodny is not null then v_vymazane := _uvolnenie_vymaz_nedviha(p_inzerat, k); end if;
  insert into aktivity (inzerat_id, makler_id, typ, poznamka, kancelaria_id)
    values (p_inzerat, auth.uid(), 'presun',
            coalesce(_meno(v_povodny), 'voľný') || ' → ' || coalesce(_meno(p_makler), 'voľný') ||
            case when v_vymazane then ' · Nedvíha vymazané' else '' end, k);
end $$;

-- SMS / email: len po hovore, ktorý je zapísaný na karte (po vymazaní Nedvíha musí nový maklér zavolať sám)
create or replace function public.oznacit_kontakt(p_inzerat text, p_typ text, p_stav boolean)
 returns void language plpgsql security definer set search_path = public as $$
declare k bigint := aktivna_kancelaria();
begin
  if p_typ not in ('sms', 'email') then raise exception 'Neznámy typ.'; end if;
  if p_stav and not exists (select 1 from prevzatia p where p.inzerat_id = p_inzerat and p.kancelaria_id = k
                            and p.posledny_hovor > now() - interval '30 days') then
    raise exception 'Najprv zavolaj a zapíš hovor – % pošleš, keď predajca nedvíha alebo si to dohodnete.',
      case when p_typ = 'sms' then 'SMS' else 'email' end;
  end if;
  perform _moj_alebo_prevezmi(p_inzerat);
  if p_typ = 'sms' then
    update prevzatia set sms = case when p_stav then now() end, sms_kto = case when p_stav then auth.uid() end
      where inzerat_id = p_inzerat and kancelaria_id = k;
  else
    update prevzatia set email = case when p_stav then now() end, email_kto = case when p_stav then auth.uid() end
      where inzerat_id = p_inzerat and kancelaria_id = k;
  end if;
  insert into aktivity (inzerat_id, makler_id, typ, kancelaria_id)
    values (p_inzerat, auth.uid(), case when p_stav then p_typ when p_typ = 'sms' then 'sms_zrusena' else 'email_zruseny' end, k);
end $$;

-- pokusy „Nedvíha“ za sebou: počíta sa od posledného hovoru s iným výsledkom alebo od uvoľnenia, ktoré Nedvíha vymazalo
create or replace function public._pokusy_nedviha(p_inzerat text, p_do timestamptz default now(), p_kancelaria bigint default null)
 returns integer language sql stable security definer set search_path = public as $$
  select count(*)::int from aktivity a
  where a.inzerat_id = p_inzerat and a.typ = 'hovor' and a.vysledok = 'Nedvíha' and a.vytvorene <= p_do
    and (p_kancelaria is null or a.kancelaria_id = p_kancelaria)
    and a.vytvorene > greatest(
      coalesce((select max(b.vytvorene) from aktivity b where b.inzerat_id = p_inzerat and b.typ = 'hovor'
                and (p_kancelaria is null or b.kancelaria_id = p_kancelaria)
                and b.vysledok <> 'Nedvíha' and b.vytvorene <= p_do), '-infinity'),
      coalesce((select max(c.vytvorene) from aktivity c where c.inzerat_id = p_inzerat and c.typ in ('uvolnenie', 'presun')
                and (p_kancelaria is null or c.kancelaria_id = p_kancelaria)
                and c.poznamka like '%Nedvíha vymazané%' and c.vytvorene <= p_do), '-infinity'))
$$;
revoke execute on function public._pokusy_nedviha(text, timestamptz, bigint) from public, anon, authenticated;
grant execute on function public._pokusy_nedviha(text, timestamptz, bigint) to service_role;
