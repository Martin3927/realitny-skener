-- Tímový chat: fotky a súbory sa nahrali, ale správa sa neodoslala („Príloha nepatrí do tejto konverzácie.“).
-- Od oddelenia kancelárií aplikácia nahráva tímové prílohy do priečinka kancelárie tim/k<kancelária>/…
-- (tak ich čítajú aj pravidlá úložiska), no poslat_spravu stále čakala starý priečinok tim/….
-- Teraz čaká priečinok kancelárie, v ktorej maklér práve pracuje. Súkromné správy (dm/…) sa nemenia.
create or replace function public.poslat_spravu(p_text text, p_prilohy jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v text := trim(coalesce(p_text, '')); v_id bigint; v_pr jsonb;
begin
  perform _over_aktivny();
  if not ma_pristup('chat') then raise exception 'Nemáte prístup k chatu.'; end if;
  v_pr := _chat_prilohy(p_prilohy, 'tim/k' || aktivna_kancelaria()::text || '/');
  if v = '' and v_pr is null then raise exception 'Správa je prázdna.'; end if;
  if length(v) > 2000 then raise exception 'Správa je príliš dlhá (max. 2000 znakov).'; end if;
  insert into spravy (makler_id, text, prilohy) values (auth.uid(), v, v_pr) returning id into v_id;
  update makleri set chat_precitane = now() where id = auth.uid();
  return v_id;
end $$;
revoke execute on function public.poslat_spravu(text, jsonb) from public, anon;
grant execute on function public.poslat_spravu(text, jsonb) to authenticated;
