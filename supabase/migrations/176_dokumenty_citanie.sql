-- Kto a ako dlho čítal dokumenty (4. 12. 2026, používateľ: „kto a ako dlho pozeral by som nastavil“):
--  • každé otvorenie dokumentu v čítačke = jeden záznam: kto, kedy, koľko sekúnd ho naozaj čítal, po ktorú stranu došiel,
--    mobil / počítač. Čas počíta aplikácia len keď je dokument na obrazovke a maklér s ním pracuje (posúva, ťuká –
--    po 2 minútach nečinnosti sa čas zastaví) a posiela ho priebežne každých 15 s aj pri zatvorení.
--  • databáza čas nepustí vyšší, než koľko reálne uplynulo od otvorenia (+5 s), najviac 24 h na jedno otvorenie.
--  • záznamy vidí len administrátor vlastnej kancelárie (prehľad pri dokumente); priamy prístup k tabuľke nemá nikto.
--  • záznamy sa nemažú (pri zmazaní dokumentu odídu s ním); pri „Nahradiť PDF“ ostávajú – je to ten istý dokument.

create table if not exists public.dokumenty_citanie (
  id bigint generated always as identity primary key,
  dokument_id bigint not null references public.dokumenty(id) on delete cascade,
  kancelaria_id bigint not null,
  makler_id uuid not null references public.makleri(id) on delete cascade,
  zaciatok timestamptz not null default now(),
  posledne timestamptz not null default now(),
  sekundy integer not null default 0 check (sekundy between 0 and 86400),
  max_strana integer not null default 1 check (max_strana >= 1),
  mobil boolean not null default false
);
create index if not exists dokumenty_citanie_kanc_dok on public.dokumenty_citanie (kancelaria_id, dokument_id);
alter table public.dokumenty_citanie enable row level security;
revoke all on public.dokumenty_citanie from anon, authenticated;

-- otvorenie dokumentu → nový záznam (vráti jeho id pre priebežný zápis času)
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
  insert into dokumenty_citanie (dokument_id, kancelaria_id, makler_id, mobil)
    values (p_dokument, k, auth.uid(), coalesce(p_mobil, false)) returning id into v_id;
  return v_id;
end $$;

-- priebežný zápis: celkový čas čítania v tomto otvorení a najďalej dosiahnutá strana (len vlastný záznam, nikdy nižšie)
create or replace function public.dokument_citanie_ping(p_id bigint, p_sekundy integer, p_strana integer) returns void
language plpgsql security definer set search_path = public as $$
begin
  update dokumenty_citanie c set
    sekundy = greatest(c.sekundy, least(greatest(coalesce(p_sekundy, 0), 0), extract(epoch from now() - c.zaciatok)::int + 5, 86400)),
    max_strana = greatest(c.max_strana, least(greatest(coalesce(p_strana, 1), 1), coalesce((select nullif(d.strany, 0) from dokumenty d where d.id = c.dokument_id), 10000))),
    posledne = now()
  where c.id = p_id and c.makler_id = auth.uid();
end $$;

-- prehľad pre administrátora: po dokumente a maklérovi – koľkokrát otvoril, ako dlho spolu čítal, najďalej strana, prvé a posledné otvorenie
create or replace function public.dokumenty_citanost() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare k bigint := _dokumenty_admin();
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object('dokument_id', dokument_id, 'makler_id', makler_id, 'otvorenia', otvorenia, 'sekundy', sekundy,
             'max_strana', max_strana, 'prve', prve, 'posledne', posledne, 'mobil', mobil) order by dokument_id, posledne desc)
    from (select dokument_id, makler_id, count(*) otvorenia, sum(sekundy) sekundy, max(max_strana) max_strana,
                 min(zaciatok) prve, max(posledne) posledne, bool_or(mobil) mobil
          from dokumenty_citanie where kancelaria_id = k group by dokument_id, makler_id) x), '[]'::jsonb);
end $$;

revoke execute on function public.dokument_citanie_start(bigint, boolean) from public, anon;
revoke execute on function public.dokument_citanie_ping(bigint, integer, integer) from public, anon;
revoke execute on function public.dokumenty_citanost() from public, anon;
grant execute on function public.dokument_citanie_start(bigint, boolean) to authenticated;
grant execute on function public.dokument_citanie_ping(bigint, integer, integer) to authenticated;
grant execute on function public.dokumenty_citanost() to authenticated;
