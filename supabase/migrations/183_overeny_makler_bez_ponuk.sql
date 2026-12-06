-- =====================================================================
-- 183: Overený maklér sa na portáli ukáže aj bez ponúk a bez zverejneného webu
--  portal_makleri() doteraz vracal len maklérov s aspoň jednou ponukou na portáli
--  alebo so zverejneným osobným webom. Overený maklér (aktívne preverenie s platnou
--  pečaťou, odznaky na portáli zapnuté) teraz pribudne vždy – v sekcii Makléri,
--  v zozname overených na stránke /nehnutelnosti/overenie aj na stránke kancelárie.
--  Karta makléra bez ponúk ukáže len kontakt (telefón / e-mail), bez tlačidla Ponuky.
-- =====================================================================
create or replace function public.portal_makleri()
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with pv as (
    select p.makler_id
    from preverenia p
    where p.druh = 'makler' and p.stav = 'aktivne' and p.platne_do >= current_date and p.makler_id is not null
      and coalesce((select hodnota = 'true' from nastavenia where kluc = 'preverenia_portal'), false)
  ), m as (
    select mk.*, w.adresa, w.domena, w.domena_pripojena, w.zverejnene as web,
      (select count(*) from nehnutelnosti n where n.makler_id = mk.id and _portal_viditelna(n)) as ponuk,
      coalesce((select k.slug from kancelarie k where k.id = mk.kancelaria_id), 'alpha') as kanc,
      exists (select 1 from pv where pv.makler_id = mk.id) as overeny
    from makleri mk
    left join weby w on w.makler_id = mk.id and not w.kancelaria and w.zverejnene is not null
    where mk.aktivny
  )
  select jsonb_build_object(
    'makleri', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'id', m.id, 'meno', _meno_cele(m.titul_pred, m.meno, m.titul_za), 'telefon', m.telefon, 'email', m.email,
        'foto', coalesce(case when m.foto like 'data:image/%' then m.foto end,
                         case when m.web->>'photo' ~ '^https://' then m.web->>'photo' end),
        'kancelaria', m.kanc, 'ponuk', m.ponuk,
        'oblast', nullif(left(btrim(coalesce(m.web->>'area', '')), 80), ''),
        'roky', case when (m.web->>'years') ~ '^\d{1,2}$' then (m.web->>'years')::int end,
        'web', case when m.web is not null then
                 case when m.domena is not null and m.domena_pripojena is not null then 'https://' || m.domena || '/'
                      else 'https://app.realitnytypek.sk/stranka.html?m=' || m.adresa end end))
      order by m.poradie nulls last, m.ponuk desc, m.meno) from m where m.ponuk > 0 or m.web is not null or m.overeny), '[]'::jsonb),
    'kancelarie', coalesce((select jsonb_object_agg(k, _portal_kancelaria(k)) from (select distinct kanc k from m where m.ponuk > 0 or m.web is not null or m.overeny) x), '{}'::jsonb))
$function$;

revoke execute on function public.portal_makleri() from public;
grant execute on function public.portal_makleri() to anon, authenticated;
