-- =====================================================================
-- 184: Fotka v overení + údaje z overenia na karte overeného makléra
--  * preverenia.foto – odkaz na fotku makléra / logo kancelárie (verejné úložisko „preverenia“),
--    nahráva len hlavný správca v Správe zákazníkov → Preverenia.
--  * portal_makleri(): overený maklér (aktívna pečať, odznaky zapnuté) dostane
--      fotku z overenia (prednosť pred fotkou z profilu a webu),
--      a ak ich nemá z profilu / zverejneného webu, aj telefón, e-mail, web,
--      oblasť („Kde pôsobí“) a roky praxe (len pri splnenom bode Prax).
--  * _portal_kancelaria(): overená kancelária – logo z overenia má prednosť.
-- =====================================================================
alter table public.preverenia add column if not exists foto text
  check (foto is null or (length(foto) <= 500 and foto ~ '^https?://[^[:space:]"''<>]+$'));

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('preverenia', 'preverenia', true, 5242880, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do nothing;
do $$ begin
  create policy preverenia_subory_nahrat on storage.objects for insert to authenticated
    with check (bucket_id = 'preverenia' and public.je_hlavny_spravca());
exception when duplicate_object then null; end $$;
do $$ begin
  create policy preverenia_subory_zmenit on storage.objects for update to authenticated
    using (bucket_id = 'preverenia' and public.je_hlavny_spravca());
exception when duplicate_object then null; end $$;
do $$ begin
  create policy preverenia_subory_zmazat on storage.objects for delete to authenticated
    using (bucket_id = 'preverenia' and public.je_hlavny_spravca());
exception when duplicate_object then null; end $$;
do $$ begin
  create policy preverenia_subory_citat on storage.objects for select to anon, authenticated
    using (bucket_id = 'preverenia');
exception when duplicate_object then null; end $$;

-- aktívne overenie s pečaťou na portáli (rovnaké podmienky ako portal_preverenia)
create or replace function public._preverenie_na_portali(p public.preverenia)
 returns boolean language sql stable security definer set search_path = public as $$
  select p.stav = 'aktivne' and p.platne_do >= current_date
     and coalesce((select hodnota = 'true' from nastavenia where kluc = 'preverenia_portal'), false)
$$;
revoke all on function public._preverenie_na_portali(public.preverenia) from public, anon, authenticated;

create or replace function public.portal_makleri()
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with pv as (
    select p.makler_id, p.foto, p.telefon, p.email, p.web,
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
      pv.web as pv_web, pv.oblast as pv_oblast, pv.roky as pv_roky
    from makleri mk
    left join weby w on w.makler_id = mk.id and not w.kancelaria and w.zverejnene is not null
    left join pv on pv.makler_id = mk.id
    where mk.aktivny
  )
  select jsonb_build_object(
    'makleri', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'id', m.id, 'meno', _meno_cele(m.titul_pred, m.meno, m.titul_za),
        'telefon', coalesce(nullif(btrim(m.telefon), ''), nullif(btrim(m.pv_telefon), '')),
        'email', coalesce(nullif(btrim(m.email), ''), nullif(btrim(m.pv_email), '')),
        'foto', coalesce(case when m.pv_foto ~ '^https://' then m.pv_foto end,
                         case when m.foto like 'data:image/%' then m.foto end,
                         case when m.web->>'photo' ~ '^https://' then m.web->>'photo' end),
        'kancelaria', m.kanc, 'ponuk', m.ponuk,
        'oblast', coalesce(nullif(left(btrim(coalesce(m.web->>'area', '')), 80), ''), m.pv_oblast),
        'roky', coalesce(case when (m.web->>'years') ~ '^\d{1,2}$' then (m.web->>'years')::int end, m.pv_roky),
        'web', case when m.web is not null then
                 case when m.domena is not null and m.domena_pripojena is not null then 'https://' || m.domena || '/'
                      else 'https://app.realitnytypek.sk/stranka.html?m=' || m.adresa end
               when m.pv_web ~ '^https?://[^[:space:]"''<>]+$' then m.pv_web end))
      order by m.poradie nulls last, m.ponuk desc, m.meno) from m where m.ponuk > 0 or m.web is not null or m.overeny), '[]'::jsonb),
    'kancelarie', coalesce((select jsonb_object_agg(k, _portal_kancelaria(k)) from (select distinct kanc k from m where m.ponuk > 0 or m.web is not null or m.overeny) x), '{}'::jsonb))
$function$;
revoke execute on function public.portal_makleri() from public;
grant execute on function public.portal_makleri() to anon, authenticated;

create or replace function public._portal_kancelaria(p_kancelaria text)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with k as (select coalesce((select id from kancelarie where slug = p_kancelaria), 1) as id)
  select coalesce(_kancelaria_verejne((select id from k)), '{}'::jsonb)
      || jsonb_strip_nulls(jsonb_build_object('id', p_kancelaria,
           'logo', coalesce(
             (select p.foto from preverenia p
               where p.druh = 'kancelaria' and p.kancelaria_id = (select id from k) and p.foto ~ '^https://' and _preverenie_na_portali(p)
               order by p.id limit 1),
             nullif(_nk('vzhlad', (select id from k))::jsonb->>'logo', ''))))
$function$;
