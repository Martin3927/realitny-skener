-- =====================================================================
-- 156: Prebiehajúce obchody sa zapínajú maklérom v Makléroch (právo „obchody“, ako ToDo List)
--  * administrátor ich má vždy, maklér len keď mu ich administrátor zapne (predvolene vypnuté)
--  * bez práva maklér sekciu nevidí, obchod nezaloží ani nemení a nedá sa mu sprístupniť;
--    pripomienky končiacich dohôd vtedy dostane administrátor
--  * obchody makléra sa pri vypnutí nemažú
-- =====================================================================
create or replace function public.nastavit_pristup_maklera(p_id uuid, p_pristup text[])
returns void language plpgsql security definer set search_path = public as $$
begin
  perform _over_admin();
  if exists (select 1 from unnest(coalesce(p_pristup, '{}')) x
             where x not in ('inzeraty', 'schrankovanie', 'nehnutelnosti', 'klienti', 'chat', 'matterport', 'kalendar', 'mapa', 'kataster', 'asistent', 'web',
                             'recenzie', 'provizie', 'siete', 'odhady', 'kontakty', 'todo', 'obchody')) then
    raise exception 'Neznáma sekcia.';
  end if;
  update makleri set pristup = coalesce(p_pristup, '{}') where id = p_id;
end $$;

create or replace function public.smie_obchody() returns boolean
language sql stable security definer set search_path = public as $$
  select ma_pristup('nehnutelnosti') and exists (select 1 from makleri m where m.id = auth.uid() and m.aktivny and (m.rola = 'admin' or 'obchody' = any(m.pristup)))
$$;
revoke execute on function public.smie_obchody() from public, anon;
grant execute on function public.smie_obchody() to authenticated;

-- čítanie
drop policy if exists obchody_citat on public.obchody;
create policy obchody_citat on public.obchody for select to authenticated
  using (kancelaria_id = (select public.aktivna_kancelaria()) and (select public.ja_aktivny()) and (select public.smie_obchody())
         and ((select public.ja_admin()) or makler_id = (select auth.uid()) or (select auth.uid()) = any(zdielane)));
drop policy if exists obchody_ciele_citat on public.obchody_ciele;
create policy obchody_ciele_citat on public.obchody_ciele for select to authenticated
  using (kancelaria_id = (select public.aktivna_kancelaria()) and (select public.ja_aktivny()) and (select public.smie_obchody())
         and ((select public.ja_admin()) or makler_id = (select auth.uid())));

-- zápis (ulozit_obchod, zmazat_obchod, obchod_dokumenty): stráži spúšťač, aby to platilo pre všetky funkcie naraz
create or replace function public._obchody_pravo() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  -- pg_trigger_depth() = 1: priama zmena z funkcie; vnorené (napr. zmazanie ponuky → nehnutelnost_id = null) nestrážime
  if pg_trigger_depth() = 1 and auth.uid() is not null and not smie_obchody() then
    raise exception 'Prebiehajúce obchody ti administrátor zatiaľ nezapol.' using errcode = '42501';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
revoke execute on function public._obchody_pravo() from public, anon, authenticated;
drop trigger if exists obchody_pravo on public.obchody;
create trigger obchody_pravo before insert or update or delete on public.obchody for each row execute function public._obchody_pravo();

-- súbory obchodu
create or replace function public._obchod_subor(p_name text, p_zapis boolean) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare f text[] := storage.foldername(p_name); o obchody;
begin
  if auth.uid() is null or coalesce(array_length(f, 1), 0) <> 2 or f[1] !~ '^\d{1,18}$' or f[2] !~ '^\d{1,18}$' or position('..' in p_name) > 0 then return false; end if;
  select * into o from obchody where id = f[2]::bigint and kancelaria_id = f[1]::bigint;
  if not found or o.kancelaria_id <> aktivna_kancelaria() or not ja_aktivny() or not smie_obchody() then return false; end if;
  if ja_admin() or o.makler_id = auth.uid() then return true; end if;
  return not p_zapis and auth.uid() = any(o.zdielane);
end $$;
revoke execute on function public._obchod_subor(text, boolean) from public, anon;
grant execute on function public._obchod_subor(text, boolean) to authenticated;

-- sprístupniť sa dá len kolegom, ktorí majú obchody zapnuté
create or replace function public._obchod_kolegovia(p_kancelaria bigint, p_makler uuid, p_ids uuid[]) returns uuid[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(distinct m.id), '{}')
  from makleri m
  where m.id = any(coalesce(p_ids, '{}')) and m.aktivny and m.kancelaria_id = p_kancelaria and m.id is distinct from p_makler
    and (m.rola = 'admin' or 'obchody' = any(m.pristup))
$$;
revoke execute on function public._obchod_kolegovia(bigint, uuid, uuid[]) from public, anon, authenticated;

create or replace function public.upozornit_na_obchody() returns integer
language plpgsql security definer set search_path = public as $$
declare r record; v_komu uuid; v_n int := 0; v_dni int; v_text text; v_co text;
begin
  for r in
    select o.id, o.makler_id, o.kancelaria_id, o.nazov, o.kupujuci_meno, o.predavajuci_meno, 'rezervacna' as co, o.rezervacna_do as koniec
      from obchody o
     where o.stav not in ('dokonceny', 'zruseny') and o.rezervacna_do is not null and (o.rezervacna_do - current_date) in (7, 3, 1, 0)
    union all
    select o.id, o.makler_id, o.kancelaria_id, o.nazov, o.kupujuci_meno, o.predavajuci_meno, 'sprostredkovanie', o.sprostredkovanie_do
      from obchody o
     where o.stav not in ('dokonceny', 'zruseny') and o.sprostredkovanie and o.sprostredkovanie_do is not null
       and (o.sprostredkovanie_do - current_date) in (14, 3, 0)
       -- zmluvu pri ponuke pripomína už upozornit_na_zmluvy – nepripomínať dvakrát
       and not exists (select 1 from nehnutelnosti_interne i join nehnutelnosti x on x.id = i.nehnutelnost_id
                        where i.nehnutelnost_id = o.nehnutelnost_id and i.zmluva and i.zmluva_do = o.sprostredkovanie_do
                          and x.stav in ('aktivne', 'rezervovane', 'neaktivne', 'koncept'))
  loop
    v_dni := r.koniec - current_date;
    v_co := case when r.co = 'rezervacna' then 'rezervačná dohoda' else 'dohoda o sprostredkovaní' end;
    -- maklér obchodu, ak ich má zapnuté; inak administrátor kancelárie
    v_komu := coalesce((select id from makleri where id = r.makler_id and aktivny and (rola = 'admin' or 'obchody' = any(pristup))),
                       (select id from makleri where rola = 'admin' and aktivny and kancelaria_id = r.kancelaria_id order by vytvorene limit 1));
    if v_komu is null then continue; end if;
    v_text := case when v_dni = 0 then 'Dnes končí ' || v_co || ': '
                   when v_dni = 1 then 'Zajtra končí ' || v_co || ': '
                   else upper(left(v_co, 1)) || substr(v_co, 2) || ' končí o ' || _dni_text(v_dni) || ' (' || to_char(r.koniec, 'DD.MM.YYYY') || '): ' end ||
              left(r.nazov, 90) ||
              case when r.co = 'rezervacna' then coalesce(' · kupujúci ' || r.kupujuci_meno, '') || '. Skontroluj financovanie a termín kúpnej zmluvy, prípadne dohodni predĺženie.'
                   else coalesce(' · predávajúci ' || r.predavajuci_meno, '') || '. Dohodni predĺženie.' end;
    if exists (select 1 from pripomienky where obchod_id = r.id and druh = 'obchod' and vytvorene::date = current_date and poznamka = v_text) then continue; end if;
    insert into pripomienky (makler_id, obchod_id, cas, poznamka, druh, kancelaria_id)
    values (v_komu, r.id, now(), left(v_text, 500), 'obchod', r.kancelaria_id);
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;
revoke execute on function public.upozornit_na_obchody() from public, anon, authenticated;
