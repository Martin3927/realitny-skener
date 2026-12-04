-- Dokumenty ako prepínač pre makléra (4. 12. 2026, používateľ: „Dokumenty daj ako možnosť zapnúť a vypnúť maklérom cez admin
-- a daj im to zapnuté a upozorni ich na to, že to tam je“):
--  • nové právo 'dokumenty' v makleri.pristup – administrátor ho zapína a vypína v Makléroch (administrátor vidí Dokumenty vždy)
--  • všetkým doterajším maklérom sa zapne; nový maklér ho má zapnuté predvolene (manuály sú hlavne pre nových)
--  • čítanie podrubrík, dokumentov aj PDF v úložisku len s týmto právom (stráži to databáza, nie len aplikácia)
--  • jednorazové upozornenie maklérom (nie administrátorom) v kanceláriách, ktoré majú nahraté dokumenty:
--    do zvončeka a do mobilu s odkazom rovno na Dokumenty (okno s novinkami majú makléri vypnuté, preto nie novinka); e-mail nie

-- 1) právo v zozname sekcií
create or replace function public.nastavit_pristup_maklera(p_id uuid, p_pristup text[])
returns void language plpgsql security definer set search_path = public as $$
begin
  perform _over_admin();
  if exists (select 1 from unnest(coalesce(p_pristup, '{}')) x
             where x not in ('inzeraty', 'schrankovanie', 'nehnutelnosti', 'klienti', 'chat', 'matterport', 'kalendar', 'mapa', 'kataster', 'asistent', 'web',
                             'recenzie', 'provizie', 'siete', 'odhady', 'kontakty', 'todo', 'obchody', 'dokumenty')) then
    raise exception 'Neznáma sekcia.';
  end if;
  update makleri set pristup = coalesce(p_pristup, '{}') where id = p_id;
end $$;

-- 2) zapnuté všetkým doterajším aj novým maklérom
alter table public.makleri alter column pristup set default
  '{inzeraty,schrankovanie,nehnutelnosti,klienti,chat,matterport,kalendar,mapa,kataster,web,recenzie,provizie,odhady,dokumenty}'::text[];
update public.makleri set pristup = array_append(pristup, 'dokumenty') where pristup is not null and not ('dokumenty' = any(pristup));

-- 3) kto smie čítať Dokumenty
create or replace function public.smie_dokumenty() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from makleri m where m.id = auth.uid() and m.aktivny and (m.rola = 'admin' or 'dokumenty' = any(m.pristup)))
$$;
revoke execute on function public.smie_dokumenty() from public, anon;
grant execute on function public.smie_dokumenty() to authenticated;

drop policy if exists dokumenty_rubriky_citat on public.dokumenty_rubriky;
create policy dokumenty_rubriky_citat on public.dokumenty_rubriky for select to authenticated
  using (kancelaria_id = (select public.aktivna_kancelaria()) and (select public.ja_aktivny()) and (select public.smie_dokumenty()));
drop policy if exists dokumenty_citat on public.dokumenty;
create policy dokumenty_citat on public.dokumenty for select to authenticated
  using (kancelaria_id = (select public.aktivna_kancelaria()) and (select public.ja_aktivny()) and (select public.smie_dokumenty()));

create or replace function public._dokument_subor(p_name text, p_zapis boolean) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare v_kanc bigint := aktivna_kancelaria();
begin
  if auth.uid() is null or v_kanc is null or coalesce(p_name, '') !~ '^\d{1,18}/[a-z0-9-]{8,64}\.pdf$'
     or split_part(p_name, '/', 1) <> v_kanc::text or not ja_aktivny() then return false; end if;
  if ja_admin() then return true; end if;
  if p_zapis or not smie_dokumenty() then return false; end if;
  return exists (select 1 from dokumenty d where d.cesta = p_name and d.kancelaria_id = v_kanc);
end $$;
revoke execute on function public._dokument_subor(text, boolean) from public, anon;
grant execute on function public._dokument_subor(text, boolean) to authenticated;

-- 4) jednorazové upozornenie maklérom: zvonček + mobil (len kancelárie s nahratými dokumentmi)
do $$
declare v_ids uuid[];
begin
  select array_agg(m.id) into v_ids from makleri m
  where m.aktivny and m.rola <> 'admin' and 'dokumenty' = any(m.pristup)
    and exists (select 1 from dokumenty d where d.kancelaria_id = m.kancelaria_id);
  if v_ids is null then return; end if;
  insert into pripomienky (makler_id, cas, poznamka, druh, kancelaria_id, email_odoslany, push_odoslany)
  select m.id, now(),
    '📄 V Týpkovi pribudli Dokumenty – manuál ku skeneru a telefonický scenár. Nájdeš ich v menu Tím → Dokumenty (aj dlaždica na Prehľade).',
    'pripomienka', m.kancelaria_id, now(), now()
  from makleri m where m.id = any(v_ids);
  begin
    perform _push_zaradit(v_ids, 'pripomienky', '📄 Nové v Týpkovi: Dokumenty',
      'Manuál ku skeneru a telefonický scenár nájdeš v menu Tím → Dokumenty.', './#dokumenty', 'typek-dokumenty');
  exception when others then raise notice 'Upozornenie do mobilu sa nezaradilo: %', sqlerrm;
  end;
end $$;
