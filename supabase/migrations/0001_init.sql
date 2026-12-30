-- Bean Table MVP. All game mutations happen in SECURITY DEFINER RPCs.
create extension if not exists pgcrypto;

create table if not exists public.games (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  status text not null default 'lobby' check (status in ('lobby','playing','finished')),
  host_id uuid not null,
  current_player_id uuid,
  turn_number integer not null default 0,
  phase text not null default 'lobby',
  planted_count integer not null default 0,
  deck text[] not null default '{}',
  discard text[] not null default '{}',
  market text[] not null default '{}',
  created_at timestamptz not null default now()
);
create table if not exists public.game_players (
  id uuid primary key default gen_random_uuid(),
  game_id uuid not null references public.games(id) on delete cascade,
  user_id uuid not null,
  name text not null,
  seat integer not null,
  coins integer not null default 0,
  hand text[] not null default '{}',
  fields jsonb not null default '[]'::jsonb,
  is_host boolean not null default false,
  unique(game_id,user_id), unique(game_id,seat)
);
create table if not exists public.game_log (
  id bigint generated always as identity primary key,
  game_id uuid not null references public.games(id) on delete cascade,
  message text not null,
  created_at timestamptz not null default now()
);
alter table public.games enable row level security;
alter table public.game_players enable row level security;
alter table public.game_log enable row level security;
-- No direct table access. The RPCs below verify membership and expose only a safe snapshot.
revoke all on public.games, public.game_players, public.game_log from anon, authenticated;

create or replace function public._bean_log(p_game uuid,p_message text) returns void
language sql security definer set search_path=public as $$ insert into game_log(game_id,message) values(p_game,p_message); $$;
revoke all on function public._bean_log(uuid,text) from public, anon, authenticated;

create or replace function public.create_game(p_player_name text) returns jsonb
language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); gid uuid; pid uuid; code_value text;
begin
 if uid is null then raise exception 'Sign in first.'; end if;
 if length(trim(p_player_name)) not between 1 and 18 then raise exception 'Name must be 1–18 characters.'; end if;
 code_value:=upper(substr(encode(gen_random_bytes(5),'hex'),1,6));
 insert into games(code,host_id) values(code_value,uid) returning id into gid;
 insert into game_players(game_id,user_id,name,seat,is_host) values(gid,uid,trim(p_player_name),0,true) returning id into pid;
 perform _bean_log(gid,trim(p_player_name)||' created the table.');
 return jsonb_build_object('game_id',gid,'code',code_value);
end $$;

create or replace function public.join_game(p_code text,p_player_name text) returns jsonb
language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); g games%rowtype; pid uuid; n integer;
begin
 if uid is null then raise exception 'Sign in first.'; end if;
 if length(trim(p_player_name)) not between 1 and 18 then raise exception 'Name must be 1–18 characters.'; end if;
 select * into g from games where code=upper(trim(p_code)) for update;
 if not found then raise exception 'Room not found.'; end if;
 if g.status<>'lobby' then raise exception 'This game has already started.'; end if;
 if exists(select 1 from game_players where game_id=g.id and user_id=uid) then return jsonb_build_object('game_id',g.id); end if;
 select count(*) into n from game_players where game_id=g.id;
 if n>=7 then raise exception 'This table is full (7 players maximum).'; end if;
 insert into game_players(game_id,user_id,name,seat) values(g.id,uid,trim(p_player_name),n) returning id into pid;
 perform _bean_log(g.id,trim(p_player_name)||' joined the table.');
 return jsonb_build_object('game_id',g.id);
end $$;

create or replace function public.get_game_snapshot(p_game_id uuid) returns jsonb
language plpgsql security definer set search_path=public as $$
declare g games%rowtype; me game_players%rowtype; players jsonb; logs jsonb;
begin
 select * into g from games where id=p_game_id;
 if not found then raise exception 'Game not found.'; end if;
 select * into me from game_players where game_id=g.id and user_id=auth.uid();
 if not found then raise exception 'You are not a player in this game.'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'seat',p.seat,'coins',p.coins,'fields',p.fields,'is_host',p.is_host) order by p.seat),'[]'::jsonb)
 into players from game_players p where p.game_id=g.id;
 select coalesce(jsonb_agg(jsonb_build_object('at',l.created_at,'message',l.message) order by l.id),'[]'::jsonb)
 into logs from (select * from game_log where game_id=g.id order by id desc limit 40) l;
 return jsonb_build_object('id',g.id,'code',g.code,'status',g.status,'phase',g.phase,'current_player_id',g.current_player_id,'turn_number',g.turn_number,'deck_count',cardinality(g.deck),'discard_count',cardinality(g.discard),'market',to_jsonb(g.market),'players',players,'hand',to_jsonb(me.hand),'me',me.id,'log',logs);
end $$;

create or replace function public.start_game(p_game_id uuid) returns jsonb
language plpgsql security definer set search_path=public as $$
declare g games%rowtype; p record; deck_value text[]; bean text; i integer; j integer; tmp text;
begin
 select * into g from games where id=p_game_id for update;
 if not found then raise exception 'Game not found.'; end if;
 if g.host_id<>auth.uid() then raise exception 'Only the host can start the game.'; end if;
 if g.status<>'lobby' then raise exception 'Game already started.'; end if;
 if (select count(*) from game_players where game_id=g.id)<2 then raise exception 'At least two players are required.'; end if;
 -- Prototype deck: replace counts/thresholds with the exact edition you own before public release.
 deck_value:=array[]::text[];
 for bean,i in select * from (values ('blue',20),('chili',18),('stink',16),('green',14),('soy',12),('black',10),('red',8),('garden',6),('coffee',24),('wax',22),('cocoa',4)) as b(bean,n) loop
   for j in 1..i loop deck_value:=array_append(deck_value,bean); end loop;
 end loop;
 -- Fisher-Yates shuffle.
 for i in reverse array_length(deck_value,1)..2 loop
   j:=1+floor(random()*i)::integer; tmp:=deck_value[i]; deck_value[i]:=deck_value[j]; deck_value[j]:=tmp;
 end loop;
 for p in select * from game_players where game_id=g.id order by seat loop
   update game_players set hand=deck_value[1:5] where id=p.id;
   deck_value:=deck_value[6:array_length(deck_value,1)];
 end loop;
 update games set status='playing',phase='plant',turn_number=1,current_player_id=(select id from game_players where game_id=g.id order by seat limit 1),deck=deck_value where id=g.id;
 perform _bean_log(g.id,'The game started.');
 return jsonb_build_object('game_id',g.id);
end $$;

create or replace function public.plant_card(p_game_id uuid,p_hand_index integer) returns jsonb
language plpgsql security definer set search_path=public as $$
declare g games%rowtype; p game_players%rowtype; bean text; fields_value jsonb; idx integer; field_cards jsonb;
begin
 select * into g from games where id=p_game_id for update;
 select * into p from game_players where game_id=g.id and user_id=auth.uid() for update;
 if not found then raise exception 'Player not found.'; end if;
 if g.status<>'playing' or g.current_player_id<>p.id then raise exception 'It is not your turn.'; end if;
 if p_hand_index<>0 then raise exception 'Plant from the front of your hand; hand order cannot be changed.'; end if;
 if g.planted_count>=2 then raise exception 'You have already planted twice this turn.'; end if;
 if cardinality(p.hand)=0 then raise exception 'Your hand is empty.'; end if;
 bean:=p.hand[1]; fields_value:=p.fields;
 select ordinality-1 into idx from jsonb_array_elements(fields_value) with ordinality f(v,ordinality) where v->>0=bean limit 1;
 if idx is null then
   if jsonb_array_length(fields_value)>=3 then raise exception 'You must harvest a field before planting a new bean type.'; end if;
   fields_value:=fields_value||jsonb_build_array(jsonb_build_array(bean));
 else
   field_cards:=fields_value->idx; fields_value:=jsonb_set(fields_value,array[idx::text],field_cards||to_jsonb(bean));
 end if;
 update game_players set hand=p.hand[2:cardinality(p.hand)],fields=fields_value where id=p.id;
 update games set planted_count=planted_count+1 where id=g.id;
 perform _bean_log(g.id,p.name||' planted a '||bean||' bean.');
 return jsonb_build_object('game_id',g.id);
end $$;

create or replace function public.harvest_field(p_game_id uuid,p_field_index integer) returns jsonb
language plpgsql security definer set search_path=public as $$
declare g games%rowtype; p game_players%rowtype; f jsonb; bean text; n integer; earned_coins integer; threshold integer;
begin
 select * into g from games where id=p_game_id for update;
 select * into p from game_players where game_id=g.id and user_id=auth.uid() for update;
 if not found then raise exception 'Player not found.'; end if;
 if g.status<>'playing' then raise exception 'Game is not active.'; end if;
 if p_field_index<0 or p_field_index>=jsonb_array_length(p.fields) then raise exception 'Invalid field.'; end if;
 f:=p.fields->p_field_index; bean:=f->>0; n:=jsonb_array_length(f);
 -- Simplified coin thresholds for the prototype; these are configurable in this function.
 threshold:=case bean when 'cocoa' then 2 when 'coffee' then 2 when 'wax' then 3 when 'garden' then 2 when 'red' then 3 when 'black' then 3 when 'soy' then 3 when 'green' then 3 when 'stink' then 3 when 'chili' then 3 else 4 end;
 earned_coins:=case when n>=threshold*2 then 4 when n>=threshold then 2 when n>=2 then 1 else 0 end;
 -- Delete exactly the harvested field by rebuilding the JSON array.
 update game_players set coins=game_players.coins+earned_coins, fields=(select coalesce(jsonb_agg(value order by ordinality),'[]'::jsonb) from jsonb_array_elements(p.fields) with ordinality where ordinality<>p_field_index+1) where id=p.id;
 update games set discard=discard||array(select jsonb_array_elements_text(f)) where id=g.id;
 perform _bean_log(g.id,p.name||' harvested '||n||' '||bean||' beans for '||earned_coins||' coin(s).');
 return jsonb_build_object('game_id',g.id);
end $$;

create or replace function public.transfer_card(p_game_id uuid,p_to_player_id uuid,p_hand_index integer) returns jsonb
language plpgsql security definer set search_path=public as $$
declare g games%rowtype; p game_players%rowtype; recipient game_players%rowtype; bean text; new_hand text[];
begin
 select * into g from games where id=p_game_id for update;
 select * into p from game_players where game_id=g.id and user_id=auth.uid() for update;
 select * into recipient from game_players where id=p_to_player_id and game_id=g.id for update;
 if p.id is null or recipient.id is null then raise exception 'Both players must be at this table.'; end if;
 if p_hand_index<0 or p_hand_index>=cardinality(p.hand) then raise exception 'Invalid card.'; end if;
 bean:=p.hand[p_hand_index+1];
 new_hand:=p.hand[1:p_hand_index]||p.hand[p_hand_index+2:cardinality(p.hand)];
 update game_players set hand=new_hand where id=p.id;
 update game_players set hand=hand||array[bean] where id=recipient.id;
 perform _bean_log(g.id,p.name||' transferred a '||bean||' bean to '||recipient.name||'.');
 return jsonb_build_object('game_id',g.id);
end $$;

create or replace function public.draw_cards(p_game_id uuid) returns jsonb
language plpgsql security definer set search_path=public as $$
declare g games%rowtype; p game_players%rowtype; next_id uuid; draw_n integer; drawn text[]; new_deck text[];
begin
 select * into g from games where id=p_game_id for update;
 select * into p from game_players where game_id=g.id and user_id=auth.uid() for update;
 if not found or g.current_player_id<>p.id then raise exception 'It is not your turn.'; end if;
 if g.status<>'playing' then raise exception 'Game is not active.'; end if;
 draw_n:=least(3,cardinality(g.deck));
 if draw_n>0 then drawn:=g.deck[1:draw_n]; new_deck:=g.deck[draw_n+1:cardinality(g.deck)]; else drawn:=array[]::text[]; new_deck:=g.deck; end if;
 update game_players set hand=hand||drawn where id=p.id;
 select id into next_id from game_players where game_id=g.id and seat>(select seat from game_players where id=p.id) order by seat limit 1;
 if next_id is null then select id into next_id from game_players where game_id=g.id order by seat limit 1; end if;
 update games set deck=new_deck,current_player_id=next_id,turn_number=turn_number+1,phase='plant',planted_count=0 where id=g.id;
 perform _bean_log(g.id,p.name||' drew '||draw_n||' card(s).');
 return jsonb_build_object('game_id',g.id);
end $$;

grant execute on function public.create_game(text), public.join_game(text,text), public.get_game_snapshot(uuid), public.start_game(uuid), public.plant_card(uuid,integer), public.harvest_field(uuid,integer), public.transfer_card(uuid,uuid,integer), public.draw_cards(uuid) to authenticated;
