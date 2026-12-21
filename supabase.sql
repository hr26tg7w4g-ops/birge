-- Birge: база данных для Supabase (бесплатный тариф)
-- Вставьте весь файл в Supabase → SQL Editor → New query → Run. Запускать один раз.

-- Администраторы (модерация). Себя добавите в конце файла.
create table if not exists public.admins (
  user_id uuid primary key references auth.users on delete cascade
);
alter table public.admins enable row level security;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.admins where user_id = auth.uid());
$$;

-- Тип аккаунта: 'org' = организатор, иначе гость и волонтёр. Выбирается при регистрации.
create or replace function public.is_organizer() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select raw_user_meta_data->>'role' = 'org' from auth.users where id = auth.uid()), false);
$$;
grant execute on function public.is_organizer() to authenticated;

-- События (и заявки на проверку: status = 'pending')
create table if not exists public.events (
  id uuid primary key default gen_random_uuid(),
  owner uuid default auth.uid() references auth.users on delete set null,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  title text not null check (char_length(title) <= 80),
  kind text not null check (kind in ('vol','fun')),
  topic text not null,
  city text not null,
  date date not null,
  start_time text not null,
  place text not null,
  descr text not null check (char_length(descr) <= 1000),
  org text not null,
  contact text not null,
  need int not null default 0,
  cap int not null default 0,
  q text default '',
  plan text not null default 'once' check (plan in ('once','sub')),
  poster text default '',
  vol jsonb,
  created_at timestamptz not null default now()
);
alter table public.events enable row level security;

drop policy if exists "events read" on public.events;
create policy "events read" on public.events for select
  using (status = 'approved' or owner = auth.uid() or public.is_admin());

drop policy if exists "events submit" on public.events;
create policy "events submit" on public.events for insert to authenticated
  with check (owner = auth.uid() and (public.is_admin() or (status = 'pending' and public.is_organizer())));

drop policy if exists "events moderate" on public.events;
create policy "events moderate" on public.events for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

drop policy if exists "events delete" on public.events;
create policy "events delete" on public.events for delete to authenticated
  using (public.is_admin());

-- Регистрации: одна на человека на каждое событие
create table if not exists public.regs (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events on delete cascade,
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  name text not null,
  contact text not null,
  age int,
  exp text default '',
  ans text default '',
  code text not null,
  created_at timestamptz not null default now(),
  unique (event_id, user_id)
);
alter table public.regs enable row level security;

-- Видят: сам участник, организатор этого события, администраторы
drop policy if exists "regs read" on public.regs;
create policy "regs read" on public.regs for select to authenticated
  using (user_id = auth.uid() or public.is_admin()
    or exists(select 1 from public.events e where e.id = event_id and e.owner = auth.uid()));

drop policy if exists "regs add" on public.regs;
create policy "regs add" on public.regs for insert to authenticated
  with check (user_id = auth.uid()
    and exists(select 1 from public.events e where e.id = event_id and e.status = 'approved'));

drop policy if exists "regs cancel" on public.regs;
create policy "regs cancel" on public.regs for delete to authenticated
  using (user_id = auth.uid() or public.is_admin());

-- Сколько человек записалось (без личных данных) — видно всем
create or replace function public.reg_counts()
returns table(event_id uuid, n bigint)
language sql stable security definer set search_path = public as $$
  select r.event_id, count(*) from public.regs r
  join public.events e on e.id = r.event_id and e.status = 'approved'
  group by r.event_id;
$$;
grant usage on schema public to anon, authenticated;
grant select on public.events to anon, authenticated;
grant insert, update, delete on public.events to authenticated;
grant select, insert, delete on public.regs to authenticated;
grant execute on function public.reg_counts() to anon, authenticated;
grant execute on function public.is_admin() to anon, authenticated;

-- Постеры: публичное хранилище, загружать могут вошедшие пользователи в свою папку
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('posters', 'posters', true, 3145728, array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;

drop policy if exists "posters upload" on storage.objects;
create policy "posters upload" on storage.objects for insert to authenticated
  with check (bucket_id = 'posters' and (storage.foldername(name))[1] = auth.uid()::text);

-- Примеры событий, чтобы календарь не был пустым. Удалите, когда появятся настоящие:
-- delete from public.events where contact = 'пример';
insert into public.events (owner,status,title,kind,topic,city,date,start_time,place,descr,org,contact,need,vol)
select null,'approved',*
from (values
 ('Уборка парка Навои','vol','Экология','Ош',current_date+3,'10:00','Парк им. Навои, центральный вход','Собираем мусор вдоль арыков и аллей.','Echo Osh','пример',20,
   '{"age":14,"crit":"От 14 лет\nГотовность работать на улице 3 часа","tasks":"Сбор и сортировка мусора","bring":"Удобная обувь, вода","perks":["Сертификат","Питание"]}'::jsonb),
 ('Помощь приюту для животных','vol','Животные','Бишкек',current_date+4,'12:00','Приют для животных','Выгул собак, уборка вольеров, разбор корма.','Волонтёры приюта','пример',8,
   '{"age":16,"crit":"От 16 лет\nНе боитесь крупных собак","tasks":"Выгул, уборка, кормление","bring":"Одежда, которую не жалко","perks":["Волонтёрские часы"]}'::jsonb),
 ('Вечер настольных игр','fun','Культура','Каракол',current_date+2,'18:00','Молодёжный центр','Мафия, Каркассон, Codenames. Приходите с друзьями.','Клуб настольных игр','пример',0,null),
 ('Английский разговорный клуб','fun','Образование','Бишкек',current_date+5,'17:00','Городская библиотека','Говорим на английском в маленьких группах, уровень от A2.','Speak Club','пример',0,null),
 ('Хакатон для школьников','vol','IT','Ош',current_date+12,'09:00','IT-хаб','Нужны менторы для команд 14–17 лет.','IT-сообщество Оша','пример',6,
   '{"age":18,"crit":"От 18 лет\nОпыт программирования от 1 года","tasks":"Помогать командам с идеями и кодом","bring":"Ноутбук","perks":["Рекомендательное письмо","Питание"]}'::jsonb)
) as t(title,kind,topic,city,date,start_time,place,descr,org,contact,need,vol)
where not exists (select 1 from public.events where contact = 'пример');

-- СДЕЛАТЬ СЕБЯ АДМИНОМ (после того как зарегистрируетесь на сайте).
-- Впишите свою почту и запустите только эту строку:
-- insert into public.admins (user_id) select id from auth.users where email = 'ваша@почта.com';
-- Если регистрировались по номеру телефона (цифры с кодом страны, без плюса):
-- insert into public.admins (user_id) select id from auth.users where email = '996700123456@hr26tg7w4g-ops.github.io';

-- Коды подтверждения номера через Telegram. Доступ только у функции supabase/functions/tg.
create table if not exists public.phone_codes (
  id uuid primary key default gen_random_uuid(),
  phone text not null,
  purpose text not null check (purpose in ('signup','reset')),
  nonce text not null unique,
  chat_id bigint,
  code_hash text,
  attempts int not null default 0,
  open boolean not null default false, -- регистрация без кода, пока Gateway не включён
  ip text,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null
);
alter table public.phone_codes enable row level security;
revoke all on public.phone_codes from anon, authenticated;
grant select, insert, update, delete on public.phone_codes to service_role;

create or replace function public.uid_by_email(e text) returns uuid
language sql stable security definer set search_path = '' as $$
  select id from auth.users where email = lower(e) limit 1;
$$;
revoke execute on function public.uid_by_email(text) from public, anon, authenticated;
grant execute on function public.uid_by_email(text) to service_role;

-- Платные и бесплатные события. Деньги идут напрямую организатору, Birge их не принимает.
alter table public.events add column if not exists price int not null default 0;
alter table public.events drop constraint if exists events_price_ok;
alter table public.events add constraint events_price_ok check (price between 0 and 1000000 and (kind = 'fun' or price = 0));

-- none = не оплачено, sent = участник отметил перевод, paid = организатор подтвердил
alter table public.regs add column if not exists pay text not null default 'none';
alter table public.regs drop constraint if exists regs_pay_ok;
alter table public.regs add constraint regs_pay_ok check (pay in ('none','sent','paid'));

-- Реквизиты отдельно от событий: их видят только записавшиеся, организатор и администраторы.
-- После отправки организатор поменять их не может, чтобы не подменил после проверки.
create table if not exists public.event_pay (
  event_id uuid primary key references public.events on delete cascade,
  methods jsonb not null check (jsonb_typeof(methods) = 'array' and jsonb_array_length(methods) between 1 and 3 and length(methods::text) < 1500)
);
alter table public.event_pay enable row level security;
revoke all on public.event_pay from anon, authenticated;
grant select, insert, update on public.event_pay to authenticated;

drop policy if exists "pay read" on public.event_pay;
create policy "pay read" on public.event_pay for select to authenticated
  using (public.is_admin()
    or exists(select 1 from public.events e where e.id = event_id and e.owner = auth.uid())
    or exists(select 1 from public.regs r where r.event_id = event_pay.event_id and r.user_id = auth.uid()));
drop policy if exists "pay add" on public.event_pay;
create policy "pay add" on public.event_pay for insert to authenticated
  with check (public.is_admin()
    or exists(select 1 from public.events e where e.id = event_id and e.owner = auth.uid() and e.status = 'pending'));
drop policy if exists "pay edit" on public.event_pay;
create policy "pay edit" on public.event_pay for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- Записаться сразу «оплаченным» нельзя; отменить запись после перевода тоже (сначала организатор снимает отметку)
drop policy if exists "regs add" on public.regs;
create policy "regs add" on public.regs for insert to authenticated
  with check (user_id = auth.uid() and pay = 'none'
    and exists(select 1 from public.events e where e.id = event_id and e.status = 'approved'));
drop policy if exists "regs cancel" on public.regs;
create policy "regs cancel" on public.regs for delete to authenticated
  using ((user_id = auth.uid() and pay = 'none') or public.is_admin());

-- Событие и реквизиты сохраняются вместе или не сохраняются совсем. Права проверяют правила таблиц.
create or replace function public.submit_paid_event(ev jsonb, pay jsonb) returns uuid
language plpgsql security invoker set search_path = '' as $$
declare i uuid := gen_random_uuid();
begin
  insert into public.events (id,owner,status,title,kind,topic,city,date,start_time,place,descr,org,contact,need,cap,q,plan,poster,vol,price)
  select i, auth.uid(), 'pending', x.title, x.kind, x.topic, x.city, x.date, x.start_time, x.place, x.descr, x.org, x.contact,
    0, coalesce(x.cap,0), x.q, x.plan, x.poster, null, x.price
  from jsonb_populate_record(null::public.events, ev) x;
  insert into public.event_pay (event_id, methods) values (i, pay);
  return i;
end $$;

-- Участник: «Я оплатил»
create or replace function public.pay_sent(ev uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  update public.regs r set pay = 'sent' where r.event_id = ev and r.user_id = auth.uid() and r.pay = 'none'
    and exists(select 1 from public.events e where e.id = ev and e.price > 0);
  return found;
end $$;

-- Организатор события или администратор: подтвердить оплату или снять отметку
create or replace function public.pay_mark(ev uuid, usr uuid, ok boolean) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  update public.regs r set pay = case when ok then 'paid' else 'none' end
  where r.event_id = ev and r.user_id = usr
    and exists(select 1 from public.events e where e.id = ev and e.price > 0 and (e.owner = auth.uid() or public.is_admin()));
  return found;
end $$;
revoke execute on function public.submit_paid_event(jsonb,jsonb), public.pay_sent(uuid), public.pay_mark(uuid,uuid,boolean) from public, anon;
grant execute on function public.submit_paid_event(jsonb,jsonb), public.pay_sent(uuid), public.pay_mark(uuid,uuid,boolean) to authenticated;

-- Чеки об оплате: скриншот в закрытом хранилище и номер операции
create table if not exists public.pay_receipts (
  event_id uuid not null,
  user_id uuid not null,
  op text not null check (op ~ '^[0-9A-ZА-ЯЁ]{4,40}$'),
  file text not null,
  rejected boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (event_id, user_id),
  foreign key (event_id, user_id) references public.regs (event_id, user_id) on delete cascade
);
-- один номер операции нельзя использовать на событии дважды (отклонённые чеки не мешают)
create unique index if not exists pay_receipts_op on public.pay_receipts (event_id, op) where not rejected;
alter table public.pay_receipts enable row level security;
revoke all on public.pay_receipts from anon, authenticated;
grant select on public.pay_receipts to authenticated;
drop policy if exists "receipts read" on public.pay_receipts;
create policy "receipts read" on public.pay_receipts for select to authenticated
  using (user_id = auth.uid() or public.is_admin()
    or exists(select 1 from public.events e where e.id = event_id and e.owner = auth.uid()));

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('receipts', 'receipts', false, 3145728, array['image/jpeg'])
on conflict (id) do nothing;
-- путь файла: <участник>/<событие>/<имя>.jpg
drop policy if exists "receipts upload" on storage.objects;
create policy "receipts upload" on storage.objects for insert to authenticated
  with check (bucket_id = 'receipts' and (storage.foldername(name))[1] = auth.uid()::text
    and exists(select 1 from public.regs r where r.user_id = auth.uid() and r.pay = 'none' and r.event_id::text = (storage.foldername(objects.name))[2]));
drop policy if exists "receipts view" on storage.objects;
create policy "receipts view" on storage.objects for select to authenticated
  using (bucket_id = 'receipts' and ((storage.foldername(name))[1] = auth.uid()::text or public.is_admin()
    or exists(select 1 from public.events e where e.owner = auth.uid() and e.id::text = (storage.foldername(objects.name))[2])));

-- Участник отправляет чек. Без чека отметить оплату нельзя. Ответ: ok, dup (номер уже использован), no
create or replace function public.submit_receipt(ev uuid, op_no text, file text) returns text
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); o text := translate(upper(regexp_replace(op_no, '[^0-9A-Za-zА-Яа-яЁё]', '', 'g')), 'АВЕКМНОРСТУХ', 'ABEKMHOPCTYX'); -- похожие русские буквы = латинские
begin
  if me is null or o !~ '^[0-9A-ZА-ЯЁ]{4,40}$' or submit_receipt.file not like me || '/' || ev || '/%'
    or not exists(select 1 from storage.objects s where s.bucket_id = 'receipts' and s.name = submit_receipt.file) then return 'no'; end if;
  perform 1 from public.regs r join public.events e on e.id = r.event_id
    where r.event_id = ev and r.user_id = me and r.pay = 'none' and e.price > 0 for update of r;
  if not found then return 'no'; end if;
  insert into public.pay_receipts (event_id, user_id, op, file) values (ev, me, o, submit_receipt.file)
    on conflict (event_id, user_id) do update set op = excluded.op, file = excluded.file, rejected = false, created_at = now();
  update public.regs r set pay = 'sent' where r.event_id = ev and r.user_id = me;
  return 'ok';
exception when unique_violation then return 'dup';
end $$;
drop function if exists public.pay_sent(uuid);

create or replace function public.pay_mark(ev uuid, usr uuid, ok boolean) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if not exists(select 1 from public.events e where e.id = ev and e.price > 0 and (e.owner = auth.uid() or public.is_admin())) then return false; end if;
  update public.regs r set pay = case when ok then 'paid' else 'none' end where r.event_id = ev and r.user_id = usr;
  if not found then return false; end if;
  update public.pay_receipts p set rejected = not ok where p.event_id = ev and p.user_id = usr;
  return true;
end $$;
revoke execute on function public.submit_receipt(uuid,text,text) from public, anon;
grant execute on function public.submit_receipt(uuid,text,text) to authenticated;
