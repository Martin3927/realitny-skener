-- =====================================================================
-- 192: Dokumenty – zamknutá podrubrika (napr. Školiaci program, kým sa pripravuje)
--  * administrátor môže podrubriku zamknúť / odomknúť (aj pri vytvorení alebo úprave)
--  * maklér zamknutú podrubriku vidí len ako dlaždicu so zámkom: dokumenty v nej nevidí,
--    nemôže otvoriť ich PDF ani si zapísať čítanie
--  * administrátor ju vidí celú, nahráva do nej a môže si dokumenty prečítať
--  * pre Alpha Reality (kancelária 1) pribudne zamknutá podrubrika „Školiaci program“
-- =====================================================================
alter table public.dokumenty_rubriky add column if not exists zamknuta boolean not null default false;

-- je dokument v zamknutej podrubrike?
create or replace function public._dokument_zamknuty(p_rubrika bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from dokumenty_rubriky r where r.id = p_rubrika and r.zamknuta)
$$;
revoke execute on function public._dokument_zamknuty(bigint) from public, anon;
grant execute on function public._dokument_zamknuty(bigint) to authenticated;

-- dokumenty zamknutej podrubriky vidí len administrátor
drop policy if exists dokumenty_citat on public.dokumenty;
create policy dokumenty_citat on public.dokumenty for select to authenticated
  using (kancelaria_id = (select public.aktivna_kancelaria()) and (select public.ja_aktivny()) and (select public.smie_dokumenty())
         and ((select public.ja_admin()) or not public._dokument_zamknuty(rubrika_id)));

-- súbor PDF zo zamknutej podrubriky maklér neotvorí
create or replace function public._dokument_subor(p_name text, p_zapis boolean) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare v_kanc bigint := aktivna_kancelaria();
begin
  if auth.uid() is null or v_kanc is null or coalesce(p_name, '') !~ '^\d{1,18}/[a-z0-9-]{8,64}\.pdf$'
     or split_part(p_name, '/', 1) <> v_kanc::text or not ja_aktivny() then return false; end if;
  if ja_admin() then return true; end if;
  if p_zapis or not smie_dokumenty() then return false; end if;
  return exists (select 1 from dokumenty d join dokumenty_rubriky r on r.id = d.rubrika_id
                 where d.cesta = p_name and d.kancelaria_id = v_kanc and not r.zamknuta);
end $$;
revoke execute on function public._dokument_subor(text, boolean) from public, anon;
grant execute on function public._dokument_subor(text, boolean) to authenticated;

-- otvorenie dokumentu – v zamknutej podrubrike len administrátor
create or replace function public.dokument_citanie_start(p_dokument bigint, p_mobil boolean default false) returns bigint
language plpgsql security definer set search_path = public as $$
declare k bigint := aktivna_kancelaria(); v_id bigint;
begin
  if auth.uid() is null or not ja_aktivny() or not smie_dokumenty() then
    raise exception 'Dokumenty nemáš povolené.' using errcode = '42501';
  end if;
  if not exists (select 1 from dokumenty where id = p_dokument and kancelaria_id = k) then
    raise exception 'Dokument neexistuje.';
  end if;
  if not ja_admin() and exists (select 1 from dokumenty d join dokumenty_rubriky r on r.id = d.rubrika_id
                                where d.id = p_dokument and r.zamknuta) then
    raise exception 'Táto časť Dokumentov je zatiaľ zamknutá.' using errcode = '42501';
  end if;
  insert into dokumenty_citanie (dokument_id, kancelaria_id, makler_id, mobil)
    values (p_dokument, k, auth.uid(), coalesce(p_mobil, false)) returning id into v_id;
  return v_id;
end $$;
revoke execute on function public.dokument_citanie_start(bigint, boolean) from public, anon;
grant execute on function public.dokument_citanie_start(bigint, boolean) to authenticated;

-- nová podrubrika alebo úprava (názov, popis, ikona, zámok); bez „zamknuta“ v údajoch ostane zámok, ako bol
create or replace function public.dokumenty_rubrika_ulozit(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_kanc bigint := _dokumenty_admin(); v_id bigint := nullif(p->>'id', '')::bigint;
  v_nazov text := left(nullif(trim(coalesce(p->>'nazov', '')), ''), 120);
  v_popis text := left(nullif(trim(coalesce(p->>'popis', '')), ''), 300);
  v_ikona text := coalesce(nullif(p->>'ikona', ''), 'dokument');
  v_zamk boolean := case when jsonb_typeof(p->'zamknuta') = 'boolean' then (p->>'zamknuta')::boolean end;
begin
  if v_nazov is null then raise exception 'Doplň názov podrubriky.' using errcode = '22023'; end if;
  if v_ikona not in ('dokument', 'kniha', 'telefon', 'zmluva', 'skola', 'ziarovka', 'dom', 'paragraf') then v_ikona := 'dokument'; end if;
  if v_id is null then
    if (select count(*) from dokumenty_rubriky where kancelaria_id = v_kanc) >= 100 then raise exception 'Podrubrík je už priveľa (najviac 100).'; end if;
    insert into dokumenty_rubriky (kancelaria_id, nazov, popis, ikona, poradie, vytvoril, zamknuta)
    values (v_kanc, v_nazov, v_popis, v_ikona, coalesce((select max(poradie) + 1 from dokumenty_rubriky where kancelaria_id = v_kanc), 1), auth.uid(), coalesce(v_zamk, false))
    returning id into v_id;
  else
    update dokumenty_rubriky set nazov = v_nazov, popis = v_popis, ikona = v_ikona, zamknuta = coalesce(v_zamk, zamknuta), upravene = now()
     where id = v_id and kancelaria_id = v_kanc;
    if not found then raise exception 'Podrubrika sa nenašla.'; end if;
  end if;
  return v_id;
end $$;
revoke execute on function public.dokumenty_rubrika_ulozit(jsonb) from public, anon;
grant execute on function public.dokumenty_rubrika_ulozit(jsonb) to authenticated;

-- rýchle zamknutie / odomknutie podrubriky
create or replace function public.dokumenty_rubrika_zamknut(p_id bigint, p_zamknut boolean) returns boolean
language plpgsql security definer set search_path = public as $$
declare v_kanc bigint := _dokumenty_admin();
begin
  update dokumenty_rubriky set zamknuta = coalesce(p_zamknut, true), upravene = now()
   where id = p_id and kancelaria_id = v_kanc;
  if not found then raise exception 'Podrubrika sa nenašla.'; end if;
  return coalesce(p_zamknut, true);
end $$;
revoke execute on function public.dokumenty_rubrika_zamknut(bigint, boolean) from public, anon;
grant execute on function public.dokumenty_rubrika_zamknut(bigint, boolean) to authenticated;

-- Alpha Reality: zamknutá podrubrika Školiaci program (lekcie sa do nej nahrajú postupne)
do $$
begin
  if exists (select 1 from public.kancelarie where id = 1)
     and not exists (select 1 from public.dokumenty_rubriky where kancelaria_id = 1 and nazov = 'Školiaci program') then
    insert into public.dokumenty_rubriky (kancelaria_id, nazov, popis, ikona, poradie, zamknuta)
    values (1, 'Školiaci program', 'Manuál začínajúceho makléra – 8 lekcií s testami.', 'skola',
            coalesce((select max(poradie) + 1 from public.dokumenty_rubriky where kancelaria_id = 1), 1), true);
  end if;
end $$;
