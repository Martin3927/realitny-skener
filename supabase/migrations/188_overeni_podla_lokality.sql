-- =====================================================================
-- 188: Overení makléri a kancelárie podľa lokality a na mape
--  preverenia.miesta – obce z poľa „Kde pôsobí“ (oblast) so súradnicami z tabuľky lokality,
--  dopĺňa ich spúšťač pri zmene oblasti. portal_preverenia() ich posiela portálu ako
--  'miesta' [{n: obec, o: okres, lat, lon}] a 'oblast' (text). Maklér bez vlastnej oblasti
--  preberá miesta overenej kancelárie, pod ktorou je.
-- =====================================================================
alter table public.preverenia add column if not exists miesta jsonb not null default '[]'::jsonb;

create or replace function public._preverenie_miesta(p_oblast text) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('n', x.nazov, 'o', x.okres, 'lat', x.lat, 'lon', x.lon) order by x.i), '[]'::jsonb)
  from (
    select distinct on (l.id) l.id, l.nazov, l.okres, l.lat, l.lon, t.i
    from (select _bez_diakritiky(lower(regexp_replace(btrim(e), '^(okres|okr\.|mesto|obec)\s+', '', 'i'))) k, i
            from regexp_split_to_table(coalesce(p_oblast, ''), '\s*(,|;|/|\+|\s+a\s+|\s+aj\s+)\s*') with ordinality s(e, i)
           where length(btrim(e)) between 2 and 60 limit 20) t
    join lateral (select l.* from lokality l
                   where l.typ = 'obec' and l.lat is not null and l.lon is not null and _bez_diakritiky(lower(l.nazov)) = t.k
                   order by l.mesto desc nulls last, l.id limit 1) l on true
    order by l.id, t.i
  ) x
$$;
revoke all on function public._preverenie_miesta(text) from public, anon, authenticated;

create or replace function public.preverenia_miesta_pred() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' or new.oblast is distinct from old.oblast then new.miesta := _preverenie_miesta(new.oblast); end if;
  return new;
end $$;
drop trigger if exists preverenia_miesta_pred on public.preverenia;
create trigger preverenia_miesta_pred before insert or update on public.preverenia
  for each row execute function public.preverenia_miesta_pred();
update public.preverenia set miesta = public._preverenie_miesta(oblast);

create or replace function public.portal_preverenia()
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select case when coalesce((select hodnota = 'true' from nastavenia where kluc = 'preverenia_portal'), false) then
    jsonb_build_object(
      'makleri', coalesce((select jsonb_object_agg(p.makler_id::text, _preverenie_verejne(p) || jsonb_strip_nulls(jsonb_build_object(
                             'oblast', nullif(left(regexp_replace(btrim(coalesce(p.oblast, '')), '\s+', ' ', 'g'), 200), ''),
                             'miesta', case when jsonb_array_length(p.miesta) > 0 then p.miesta
                                            else coalesce((select k.miesta from preverenia k where k.id = p.nadradena_id and k.stav = 'aktivne' and k.platne_do >= current_date), '[]'::jsonb) end)))
                           from preverenia p join makleri m on m.id = p.makler_id and m.aktivny
                           where p.druh = 'makler' and p.stav = 'aktivne' and p.platne_do >= current_date), '{}'::jsonb),
      'kancelarie', coalesce((select jsonb_object_agg(k.slug, _preverenie_verejne(p) || jsonb_strip_nulls(jsonb_build_object(
                                'oblast', nullif(left(regexp_replace(btrim(coalesce(p.oblast, '')), '\s+', ' ', 'g'), 200), ''), 'miesta', p.miesta)))
                              from preverenia p join kancelarie k on k.id = p.kancelaria_id
                              where p.druh = 'kancelaria' and p.stav = 'aktivne' and p.platne_do >= current_date), '{}'::jsonb))
  else jsonb_build_object('makleri', '{}'::jsonb, 'kancelarie', '{}'::jsonb) end
$function$;
revoke execute on function public.portal_preverenia() from public;
grant execute on function public.portal_preverenia() to anon, authenticated;
