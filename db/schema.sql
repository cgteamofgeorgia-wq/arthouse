create schema if not exists bh;
revoke all on schema bh from public, anon, authenticated;
create table bh.users(id uuid primary key, name text not null, type text not null default 'person', admin boolean not null default false, verified boolean not null default false, disabled boolean not null default false, sample boolean not null default false, email text, tax text, data jsonb not null default '{}', since timestamptz not null default now());
create table bh.items(kind text not null, id text not null, owner uuid, other uuid, data jsonb not null default '{}', at timestamptz not null default now(), primary key(kind,id));
create index items_owner on bh.items(kind,owner); create index items_other on bh.items(kind,other);
create table bh.bookings(place text not null, week date not null, order_id text not null, primary key(place,week));
create table bh.visits(profile uuid, visitor uuid, day date, primary key(profile,visitor,day));
create table bh.cfg(id int primary key default 1 check(id=1), data jsonb not null, rev bigint not null default 1);
insert into bh.cfg(data) values('{"share":50,"com":10,"base":40}');
alter table bh.users enable row level security; alter table bh.items enable row level security; alter table bh.bookings enable row level security; alter table bh.visits enable row level security; alter table bh.cfg enable row level security;

create function bh.ms(t timestamptz default now()) returns bigint language sql stable set search_path='' as $$select (extract(epoch from t)*1000)::bigint$$;
create function bh.monday() returns date language sql stable set search_path='' as $$select date_trunc('week',(now() at time zone 'Asia/Tbilisi'))::date$$;
create function bh.nid() returns text language sql volatile set search_path='' as $$select replace(gen_random_uuid()::text,'-','')$$;
create function bh.pick(v text, variadic ok text[]) returns text language plpgsql immutable set search_path='' as $$begin if v is null or not v=any(ok) then raise exception 'e_req'; end if; return v; end$$;
create function bh.txt(v text, mx int, need boolean default false) returns text language plpgsql immutable set search_path='' as $$begin v:=btrim(coalesce(v,'')); if need and v='' then raise exception 'e_req'; end if; return left(v,mx); end$$;
create function bh.url(v text, need boolean default false) returns text language plpgsql immutable set search_path='' as $$begin v:=btrim(coalesce(v,'')); if v='' and not need then return ''; end if; if v !~ '^https://[^\s"<>]+$' or length(v)>500 then raise exception 'e_url'; end if; return v; end$$;
create function bh.num(v text, lo numeric, hi numeric) returns numeric language plpgsql immutable set search_path='' as $$declare n numeric; begin if coalesce(v,'')='' then return null; end if; begin n:=v::numeric; exception when others then raise exception 'e_req'; end; if n='NaN'::numeric or n<lo or n>hi then raise exception 'e_req'; end if; return n; end$$;
create function bh.img(v text) returns text language plpgsql immutable set search_path='' as $$begin if coalesce(v,'')='' then return ''; end if; if length(v)>400000 or v !~ '^data:image/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$' then raise exception 'e_ph'; end if; return v; end$$;
create function bh.imgs(v jsonb, mx int) returns jsonb language plpgsql immutable set search_path='' as $$begin if v is null or jsonb_typeof(v)<>'array' then return '[]'; end if; if jsonb_array_length(v)>mx then raise exception 'e_lim'; end if; return coalesce((select jsonb_agg(bh.img(x)) from jsonb_array_elements_text(v) x),'[]'); end$$;
create function bh.rate(u uuid) returns jsonb language sql stable set search_path='' as $$
 with v as(select count(*) n from bh.visits where profile=u), c as(select count(*) n from bh.items where kind='k' and owner=u and data->>'st'='done'), l as(select count(*) n from bh.items where kind='lk' and owner=u), a as(select coalesce(sum(jsonb_array_length(data->'weeks')),0) n from bh.items where kind='ao' and other=u and data->>'st' in('live','finished'))
 select jsonb_build_object('v',v.n,'c',c.n,'l',l.n,'a',a.n,'r',v.n+5*c.n+2*l.n+3*a.n) from v,c,l,a $$;
create function bh.pageprice(u uuid) returns numeric language sql stable set search_path='' as $$ select (data->>'base')::numeric*(case when r>=1000 then 3 when r>=200 then 2 when r>=50 then 1.5 else 1 end) from bh.cfg,(select (bh.rate(u)->>'r')::numeric r) x $$;
create function bh.tick() returns void language plpgsql set search_path='' as $$begin
 update bh.items set data=data||'{"st":"cancelled"}' where kind='ao' and data->>'st'='hold' and (data->>'till')::bigint<bh.ms();
 update bh.items set data=data||'{"st":"finished"}' where kind='ao' and data->>'st'='live' and not exists(select 1 from jsonb_array_elements_text(data->'weeks') w where w::date>=bh.monday());
 delete from bh.bookings b using bh.items i where i.kind='ao' and i.id=b.order_id and i.data->>'st' in('cancelled','rejected');
 update bh.items set data=data||'{"status":"expired"}' where kind='l' and data->>'status'='active' and (data->>'exp')::bigint<bh.ms();
end$$;
create function bh.pay(u uuid, knd text, rf text, ttl text, amt numeric, prov text) returns void language plpgsql set search_path='' as $$declare n int; begin
 perform 1 from bh.cfg where id=1 for update; select count(*)+1 into n from bh.items where kind='pay';
 insert into bh.items(kind,id,owner,data) values('pay',bh.nid(),u,jsonb_build_object('kind',knd,'ref',rf,'l',rf,'title',ttl,'amount',amt,'cur','GEL','rate',1,'prov',bh.pick(prov,'TBC iPay','BoG bpay','Payze','Visa / Mastercard','Apple Pay / Google Pay','PayPal'),'st','paid','at',bh.ms(),'inv','BH-'||to_char(now(),'YYYY')||'-'||lpad(n::text,6,'0')));
end$$;
create function bh.unpay(knd text, rf text) returns void language plpgsql set search_path='' as $$begin
 update bh.items set data=data||'{"st":"refunded"}' where kind='pay' and data->>'kind'=knd and data->>'ref'=rf and data->>'st'='paid';
 update bh.items set data=data||'{"st":"rev"}' where kind='w' and data->>'ref'=rf and data->>'st'<>'out';
end$$;

create function public.bh_rev() returns bigint language sql stable security definer set search_path='' as $$select rev from bh.cfg$$;

create function public.bh_state() returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare me uuid:=auth.uid(); adm boolean; r jsonb;
begin
 perform bh.tick();
 if not exists(select 1 from bh.users where id=me and not disabled) then me:=null; end if;
 adm:=coalesce((select admin from bh.users where id=me),false);
 select jsonb_build_object('s',me,'rev',(select rev from bh.cfg),'cfg',(select data from bh.cfg),
 'u',(select coalesce(jsonb_agg((u.data-'phone'-'web')||jsonb_build_object('id',u.id,'name',u.name,'type',u.type,'verified',u.verified,'sample',u.sample,'since',bh.ms(u.since),'rt',bh.rate(u.id))
   ||case when u.id=me or adm then jsonb_build_object('admin',u.admin,'disabled',u.disabled,'email',u.email,'tax',u.tax) else '{}' end
   ||case when u.id=me or adm or u.data->>'vis'='all' or (me is not null and coalesce(u.data->>'vis','none')='reg') then jsonb_build_object('phone',u.data->>'phone','web',u.data->>'web','email',u.email) else '{}' end order by u.since),'[]') from bh.users u where not u.disabled or adm),
 'l',(select coalesce(jsonb_agg(data||jsonb_build_object('id',id,'owner',owner,'fc',(select count(*) from bh.items f where f.kind='fav' and f.data->>'l'=i.id)) order by at),'[]') from bh.items i where kind='l' and (data->>'status'='active' or owner=me or adm)),
 'c',(select coalesce(jsonb_agg(data||jsonb_build_object('id',id,'owner',owner) order by at),'[]') from bh.items where kind='c' and (data->>'status'='verified' or owner=me or adm)),
 'r',(select coalesce(jsonb_agg(data||jsonb_build_object('id',id,'a',owner,'t',other) order by at),'[]') from bh.items where kind='r'),
 'm',(select coalesce(jsonb_agg(data||jsonb_build_object('f',owner,'t',bh.ms(at)) order by at),'[]') from bh.items where kind='m' and me in(owner,other)),
 'k',(select coalesce(jsonb_agg(data||jsonb_build_object('id',id,'to',owner,'by',other) order by at),'[]') from bh.items where kind='k' and me in(owner,other)),
 'w',(select coalesce(jsonb_agg(data||jsonb_build_object('id',id,'u',owner) order by at),'[]') from bh.items where kind='w' and (owner=me or adm)),
 'cm',(select coalesce(jsonb_agg(data||jsonb_build_object('to',owner) order by at),'[]') from bh.items where kind='cm' and owner=me),
 'pay',(select coalesce(jsonb_agg(data||jsonb_build_object('id',id,'u',owner) order by at),'[]') from bh.items where kind='pay' and (owner=me or adm)),
 'bl',(select coalesce(jsonb_agg(jsonb_build_object('a',owner,'b',other)),'[]') from bh.items where kind='bl' and owner=me),
 'rp',(select coalesce(jsonb_agg(data||jsonb_build_object('by',owner,'id',other)),'[]') from bh.items where kind='rp' and adm),
 'fv',(select coalesce(jsonb_agg(data->>'l'),'[]') from bh.items where kind='fav' and owner=me),
 'lk',(select coalesce(jsonb_object_agg(owner,x),'{}') from(select owner,jsonb_agg(other) x from bh.items where kind='lk' group by owner) q),
 'sl',(select coalesce(jsonb_agg(data||jsonb_build_object('id',id) order by at,id),'[]') from bh.items where kind='sl'),
 'ao',(select coalesce(jsonb_agg(case when adm or me in(owner,other) then data||jsonb_build_object('id',id,'by',owner,'pid',other)
    when data->>'st'='live' then jsonb_build_object('id',id,'by',owner,'pid',other,'slot',data->'slot','weeks',data->'weeks','st','live','company',data->'company','text',data->'text','url',data->'url','img',data->'img')
    else jsonb_build_object('id',id,'pid',other,'slot',data->'slot','weeks',data->'weeks','st',data->'st') end order by at),'[]') from bh.items where kind='ao' and (adm or me in(owner,other) or data->>'st' in('hold','paid','live')))
 ) into r; return r;
end$$;

create function public.bh_act(a text, p jsonb default '{}') returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare me uuid:=auth.uid(); u bh.users; i bh.items; t uuid; own uuid; buyer uuid; c text; l text; x jsonb; n numeric; k int; wk date; wks date[]; nid text:=bh.nid(); pl text;
begin
 if me is null then raise exception 'e_login'; end if;
 if a='init' then
  insert into bh.users(id,name,type,tax,email,data) select me,bh.txt(p->>'name',80,true),bh.pick(p->>'type','person','org'),bh.txt(p->>'tax',30,p->>'type'='org'),(select email from auth.users where id=me),jsonb_build_object('phone',bh.txt(p->>'phone',30),'vis','none','spec',case when coalesce(p->>'spec','')='' then '' else bh.pick(p->>'spec','lumber','concrete','tile','steel','paint','electric','plumb','roof') end) on conflict(id) do nothing;
  update bh.cfg set rev=rev+1 where id=1; return '{}';
 end if;
 select * into u from bh.users where id=me; if not found then raise exception 'e_init'; end if; if u.disabled then raise exception 'e_dis'; end if;
 perform bh.tick();
 if a in('adok','adno','wpay','refund','uver','udis','vf','rj','rkeep','rdel','slset','sladd','sltog','sldel','cfg') and not u.admin then raise exception 'e_adm'; end if;
 -- quiet actions: no change signal to other viewers
 if a='visit' then t:=(p->>'id')::uuid; if t<>me and exists(select 1 from bh.users where id=t) then insert into bh.visits values(t,me,current_date) on conflict do nothing; end if; return '{}';
 elsif a in('imp','clk') then update bh.items set data=jsonb_set(data,array[a],to_jsonb(coalesce((data->>a)::int,0)+1)) where kind='ao' and id=p->>'id' and data->>'st'='live'; return '{}';
 elsif a='view' then update bh.items set data=jsonb_set(data,'{views}',to_jsonb(coalesce((data->>'views')::int,0)+1)) where kind='l' and id=p->>'id'; return '{}'; end if;
 if (select count(*) from bh.items where (owner=me or other=me) and kind in('m','cm','k','ao','l','rp') and owner is not null and at>now()-interval '1 minute')>40 then raise exception 'e_slow'; end if;

 if a='profile' then
  update bh.users set name=bh.txt(p->>'name',80,true),data=data||jsonb_build_object('spec',case when coalesce(p->>'spec','')='' then '' else bh.pick(p->>'spec','lumber','concrete','tile','steel','paint','electric','plumb','roof') end,'city',case when coalesce(p->>'city','')='' then '' else bh.pick(p->>'city','tbilisi','batumi','kutaisi','rustavi') end,'about',bh.txt(p->>'about',1500),'phone',bh.txt(p->>'phone',30),'web',bh.url(p->>'web'),'vis',bh.pick(p->>'vis','all','reg','none'),'pads',coalesce((p->>'pads')::boolean,true),'con',jsonb_build_object('on',coalesce((p->>'con')::boolean,false),'price',coalesce(bh.num(p->>'cp',0,100000),0),'min',coalesce(bh.num(p->>'cm',10,240),30))) where id=me;
 elsif a='pics' then update bh.users set data=data||case when p?'av' then jsonb_build_object('av',bh.img(p->>'av')) else jsonb_build_object('ga',bh.imgs(p->'ga',12)) end where id=me;
 elsif a='lnew' then
  pl:=bh.pick(p->>'pkg','std','ext','pre'); perform bh.pick(p->>'type','material','service');
  x:=jsonb_build_object('type',p->>'type','title',bh.txt(p->>'title',120,true),'cat',bh.pick(p->>'cat','lumber','concrete','tile','steel','paint','electric','plumb','roof'),'city',bh.pick(p->>'city','tbilisi','batumi','kutaisi','rustavi'),'price',coalesce(bh.num(p->>'price',0,1e8),0),'desc',bh.txt(p->>'desc',4000),'pkg',pl,'ph',bh.imgs(p->'ph',case pl when 'std' then 10 else 20 end),'status','awaiting_payment','at',bh.ms(),'views',0,'bumps','[]'::jsonb);
  if p->>'type'='material' then x:=x||jsonb_build_object('unit',bh.pick(p->>'unit','pcs','ton','m2','m3','pack'),'stock',bh.num(p->>'stock',0,1e9),'brand',bh.txt(p->>'brand',60)); else x:=x||jsonb_build_object('pm',bh.pick(p->>'pm','hour','day','project'),'radius',bh.num(p->>'radius',0,10000)); end if;
  insert into bh.items(kind,id,owner,data) values('l',nid,me,x);
 elsif a in('ledit','larch','bump') then
  select * into i from bh.items where kind='l' and id=p->>'id' and owner=me for update; if not found then raise exception 'e_none'; end if;
  if a='ledit' then x:=jsonb_build_object('title',bh.txt(p->>'title',120,true),'price',coalesce(bh.num(p->>'price',0,1e8),0),'desc',bh.txt(p->>'desc',4000));
  elsif a='larch' then x:='{"status":"archived"}';
  else if i.data->>'status'<>'active' then raise exception 'e_none'; end if;
   x:=coalesce((select jsonb_agg(b) from jsonb_array_elements(i.data->'bumps') b where b::text::bigint>bh.ms()-2592000000),'[]'); if jsonb_array_length(x)>=(case i.data->>'pkg' when 'std' then 0 else 2 end) then raise exception 'bumpmax'; end if; x:=jsonb_build_object('bumps',x||to_jsonb(bh.ms()),'at',bh.ms()); end if;
  update bh.items set data=data||x where kind='l' and id=i.id;
 elsif a='pay' then
  if p->>'kind'='l' then select * into i from bh.items where kind='l' and id=p->>'id' and owner=me and data->>'status'='awaiting_payment' for update; if not found then raise exception 'e_none'; end if;
   n:=case i.data->>'pkg' when 'std' then 25 when 'ext' then 45 else 79 end; k:=case i.data->>'pkg' when 'std' then 30 when 'ext' then 60 else 90 end;
   perform bh.pay(me,'l',i.id,i.data->>'title',n,p->>'prov'); update bh.items set data=data||jsonb_build_object('status','active','at',bh.ms(),'exp',bh.ms()+k*86400000::bigint) where kind='l' and id=i.id;
  elsif p->>'kind'='a' then select * into i from bh.items where kind='ao' and id=p->>'id' and owner=me and data->>'st'='hold' and coalesce(data->>'own','ok')='ok' for update; if not found then raise exception 'e_none'; end if;
   perform bh.pay(me,'a',i.id,i.data->>'text',(i.data->>'sum')::numeric,p->>'prov'); update bh.items set data=data||'{"st":"paid"}' where kind='ao' and id=i.id;
  else select * into i from bh.items where kind='k' and id=p->>'id' and other=me and data->>'st'='pay' for update; if not found then raise exception 'e_none'; end if;
   perform bh.pay(me,'k',i.id,i.data->>'topic',(i.data->>'price')::numeric,p->>'prov'); update bh.items set data=data||'{"st":"ready"}' where kind='k' and id=i.id; end if;
 elsif a='fav' then delete from bh.items where kind='fav' and id=me||'|'||(p->>'id'); if not found and exists(select 1 from bh.items where kind='l' and id=p->>'id') then insert into bh.items(kind,id,owner,data) values('fav',me||'|'||(p->>'id'),me,jsonb_build_object('l',p->>'id')); end if;
 elsif a='like' then t:=(p->>'id')::uuid; if t=me then raise exception 'e_none'; end if; delete from bh.items where kind='lk' and id=t||'|'||me; if not found and exists(select 1 from bh.users where id=t) then insert into bh.items(kind,id,owner,other) values('lk',t||'|'||me,t,me); end if;
 elsif a='msg' then
  c:=p->>'c'; l:=split_part(c,'_',1); buyer:=split_part(c,'_',2)::uuid;
  if left(l,1)='@' then own:=substr(l,2)::uuid;
  elsif left(l,1)='~' then select * into i from bh.items where kind='k' and id=substr(l,2) and data->>'st'='live'; own:=i.owner; if buyer is distinct from i.other then raise exception 'e_none'; end if;
  else select owner into own from bh.items where kind='l' and id=l; if own=me and not exists(select 1 from bh.items where kind='m' and data->>'c'=c) then raise exception 'e_none'; end if; end if;
  if own is null or own=buyer or me not in(own,buyer) then raise exception 'e_none'; end if; t:=case when me=own then buyer else own end;
  if not exists(select 1 from bh.users where id=t) then raise exception 'e_none'; end if;
  if exists(select 1 from bh.items where kind='bl' and ((owner=t and other=me) or (owner=me and other=t))) then raise exception 'e_blocked'; end if;
  insert into bh.items(kind,id,owner,other,data) values('m',nid,me,t,jsonb_build_object('c',c,'b',bh.txt(p->>'b',4000,true)));
 elsif a='blk' then t:=(p->>'id')::uuid; insert into bh.items(kind,id,owner,other) values('bl',me||'|'||t,me,t) on conflict do nothing;
 elsif a='rpt' then insert into bh.items(kind,id,owner,other,data) values('rp',nid,me,(p->>'id')::uuid,jsonb_build_object('at',bh.ms()));
 elsif a='review' then
  t:=(p->>'t')::uuid; l:=p->>'l'; if t=me then raise exception 'noel'; end if;
  if left(l,1)='~' then if not exists(select 1 from bh.items where kind='k' and id=substr(l,2) and owner=t and other=me and data->>'st'='done') then raise exception 'noel'; end if;
  elsif not exists(select 1 from bh.items m1 join bh.items m2 on m2.kind='m' and m2.data->>'c'=m1.data->>'c' and m2.owner=t and m2.other=me where m1.kind='m' and m1.owner=me and m1.other=t and split_part(m1.data->>'c','_',1)=l) then raise exception 'noel'; end if;
  insert into bh.items(kind,id,owner,other,data) values('r',md5(me||'|'||t||'|'||l),me,t,jsonb_build_object('l',l,'q',bh.num(p->>'q',1,5),'tm',bh.num(p->>'tm',1,5),'cm',bh.num(p->>'cm',1,5),'pr',bh.num(p->>'pr',1,5),'b',bh.txt(p->>'b',1500),'rep','','at',bh.ms())) on conflict do nothing;
 elsif a='reply' then update bh.items set data=data||jsonb_build_object('rep',bh.txt(p->>'rep',1500,true)) where kind='r' and id=p->>'id' and other=me;
 elsif a='dsp' then update bh.items set data=data||'{"st":"disputed"}' where kind='r' and id=p->>'id' and other=me and data->>'st' is null;
 elsif a='rkeep' then update bh.items set data=data||'{"st":"kept"}' where kind='r' and id=p->>'id';
 elsif a='rdel' then update bh.items set data=data||'{"st":"removed"}' where kind='r' and id=p->>'id';
 elsif a='contact' then t:=(p->>'to')::uuid; if not exists(select 1 from bh.users where id=t and not disabled) then raise exception 'e_none'; end if; if exists(select 1 from bh.items where kind='bl' and owner=t and other=me) then raise exception 'e_blocked'; end if;
  insert into bh.items(kind,id,owner,other,data) values('cm',nid,t,me,jsonb_build_object('name',u.name,'email',bh.txt(p->>'email',120,true),'b',bh.txt(p->>'b',3000,true),'at',bh.ms()));
 elsif a='cert' then insert into bh.items(kind,id,owner,data) values('c',nid,me,jsonb_build_object('issuer',bh.txt(p->>'issuer',120,true),'num',bh.txt(p->>'num',60,true),'exp',bh.txt(p->>'exp',10,true),'status','submitted'));
 elsif a in('vf','rj') then update bh.items set data=data||jsonb_build_object('status',case a when 'vf' then 'verified' else 'rejected' end) where kind='c' and id=p->>'id' returning owner into t; if a='vf' then update bh.users set verified=true where id=t; end if;
 elsif a='knew' then t:=(p->>'to')::uuid; select data into x from bh.users where id=t and not disabled; if t=me or not coalesce((x->'con'->>'on')::boolean,false) then raise exception 'e_none'; end if; n:=bh.num(p->>'when',0,1e15); if n is null or n<=bh.ms() then raise exception 'e_when'; end if;
  insert into bh.items(kind,id,owner,other,data) values('k',nid,t,me,jsonb_build_object('topic',bh.txt(p->>'topic',120,true),'when',n,'how',bh.pick(p->>'how','chat','video','phone'),'min',x->'con'->'min','price',x->'con'->'price','com',(select data->'com' from bh.cfg),'st','req','at',bh.ms()));
 elsif a in('kacc','kno') then update bh.items set data=data||case a when 'kno' then '{"st":"no"}'::jsonb else jsonb_build_object('link',bh.url(p->>'link'),'st',case when (data->>'price')::numeric>0 then 'pay' else 'ready' end) end where kind='k' and id=p->>'id' and owner=me and data->>'st'='req';
 elsif a='kopen' then update bh.items set data=data||jsonb_build_object('st','live','t0',bh.ms()) where kind='k' and id=p->>'id' and me in(owner,other) and data->>'st'='ready';
 elsif a='kend' then update bh.items set data=data||'{"st":"done"}' where kind='k' and id=p->>'id' and me in(owner,other) and data->>'st'='live' returning * into i; if found and (i.data->>'price')::numeric>0 then insert into bh.items(kind,id,owner,data) values('w',nid,i.owner,jsonb_build_object('a',round((i.data->>'price')::numeric*(1-(i.data->>'com')::numeric/100),2),'k','k','ref',i.id,'st','av')); end if;
 elsif a='adnew' then
  if jsonb_typeof(p->'weeks') is distinct from 'array' then raise exception 'e_weeks'; end if;
  select array_agg(distinct w::date) into wks from jsonb_array_elements_text(p->'weeks') w; k:=coalesce(array_length(wks,1),0); if k=0 or k>26 then raise exception 'e_weeks'; end if;
  foreach wk in array wks loop if extract(isodow from wk)<>1 or wk<bh.monday() or wk>bh.monday()+182 then raise exception 'e_weeks'; end if; end loop;
  t:=nullif(p->>'pid','')::uuid; pl:='week';
  if t is not null then if t=me or not exists(select 1 from bh.users where id=t and not disabled and coalesce((data->>'pads')::boolean,true)) then raise exception 'e_none'; end if; n:=bh.pageprice(t)*k; c:='p:'||t;
  else select data into x from bh.items where kind='sl' and id=p->>'slot' and (data->>'on')::boolean; if not found then raise exception 'e_none'; end if; pl:=bh.pick(p->>'per','week','month'); if pl='month' and k%4<>0 then raise exception 'e_weeks'; end if; n:=case pl when 'month' then (x->>'mo')::numeric*k/4 else (x->>'wk')::numeric*k end; c:='s:'||(p->>'slot'); end if;
  if n is null then raise exception 'e_nopr'; end if;
  insert into bh.items(kind,id,owner,other,data) values('ao',nid,me,t,jsonb_build_object('slot',case when t is null then p->>'slot' end,'per',pl,'weeks',to_jsonb(wks),'company',bh.txt(p->>'company',120,true),'contact',bh.txt(p->>'contact',120,true),'email',bh.txt(p->>'email',120,true),'text',bh.txt(p->>'text',80,true),'url',bh.url(p->>'url',true),'img',bh.img(p->>'img'),'sum',n,'sh',case when t is null then 0 else (select (data->>'share')::numeric from bh.cfg) end,'own',case when t is null then null else 'wait' end,'st','hold','till',bh.ms(now()+interval '3 days'),'at',bh.ms(),'imp',0,'clk',0));
  begin insert into bh.bookings select c,q,nid from unnest(wks) q; exception when unique_violation then raise exception 'e_busy'; end;
 elsif a='adcan' then update bh.items set data=data||'{"st":"cancelled"}' where kind='ao' and id=p->>'id' and owner=me and data->>'st'='hold';
 elsif a in('pgok','pgno') then update bh.items set data=data||case a when 'pgok' then jsonb_build_object('own','ok','till',bh.ms(now()+interval '7 days')) else '{"own":"no","st":"rejected"}'::jsonb end where kind='ao' and id=p->>'id' and other=me and data->>'own'='wait' and data->>'st'='hold';
 elsif a='adok' then update bh.items set data=data||'{"st":"live"}' where kind='ao' and id=p->>'id' and data->>'st'='paid' returning * into i; if found and i.other is not null then insert into bh.items(kind,id,owner,data) values('w',nid,i.other,jsonb_build_object('a',round((i.data->>'sum')::numeric*(i.data->>'sh')::numeric/100,2),'k','a','ref',i.id,'st','av')); end if;
 elsif a='adno' then update bh.items set data=data||'{"st":"rejected"}' where kind='ao' and id=p->>'id' and data->>'st'='paid'; if found then perform bh.unpay('a',p->>'id'); end if;
 elsif a='wout' then update bh.items set data=data||'{"st":"req"}' where kind='w' and owner=me and data->>'st'='av';
 elsif a='wpay' then update bh.items set data=data||'{"st":"out"}' where kind='w' and owner=(p->>'id')::uuid and data->>'st'='req';
 elsif a='refund' then select * into i from bh.items where kind='pay' and id=p->>'id' and data->>'st'='paid' for update; if not found then raise exception 'e_none'; end if;
  update bh.items set data=data||'{"st":"refunded"}' where kind='pay' and id=i.id;
  if i.data->>'kind'='a' then update bh.items set data=data||'{"st":"cancelled"}' where kind='ao' and id=i.data->>'ref'; elsif i.data->>'kind'='k' then update bh.items set data=data||'{"st":"ref"}' where kind='k' and id=i.data->>'ref'; end if; perform bh.unpay(i.data->>'kind',i.data->>'ref');
 elsif a='uver' then update bh.users set verified=not verified where id=(p->>'id')::uuid;
 elsif a='udis' then if (p->>'id')::uuid=me then raise exception 'e_none'; end if; update bh.users set disabled=not disabled where id=(p->>'id')::uuid;
 elsif a='slset' then update bh.items set data=data||jsonb_build_object('wk',bh.num(p->>'wk',0,1e6),'mo',bh.num(p->>'mo',0,1e6)) where kind='sl' and id=p->>'id';
 elsif a='sladd' then insert into bh.items(kind,id,data) values('sl',nid,jsonb_build_object('name',bh.txt(p->>'name',60,true),'page',bh.pick(p->>'page','home','search','listing','companies','profile','chat'),'pos',bh.pick(p->>'pos','top','side','grid'),'wk',bh.num(p->>'wk',0,1e6),'mo',bh.num(p->>'mo',0,1e6),'on',true));
 elsif a='sltog' then update bh.items set data=jsonb_set(data,'{on}',to_jsonb(not (data->>'on')::boolean)) where kind='sl' and id=p->>'id';
 elsif a='sldel' then if exists(select 1 from bh.items where kind='ao' and data->>'slot'=p->>'id' and data->>'st' in('hold','paid','live')) then raise exception 'e_del'; end if; delete from bh.items where kind='sl' and id=p->>'id';
 elsif a='cfg' then update bh.cfg set data=jsonb_build_object('share',coalesce(bh.num(p->>'share',0,100),0),'com',coalesce(bh.num(p->>'com',0,100),0),'base',bh.num(p->>'base',0,1e6)) where id=1;
 elsif a='delacc' then
  update bh.items set data=data||'{"st":"cancelled"}' where kind='ao' and me in(owner,other) and data->>'st' in('hold','paid','live'); perform bh.tick();
  delete from bh.items where kind in('l','c','m','k','cm','fav','lk','bl','w','r') and me in(owner,coalesce(other,owner)); delete from bh.visits where me in(profile,visitor); delete from bh.users where id=me; delete from auth.users where id=me;
 else raise exception 'e_none'; end if;
 perform bh.tick(); update bh.cfg set rev=rev+1 where id=1; return jsonb_build_object('id',nid);
end$$;

revoke all on function public.bh_rev(), public.bh_state(), public.bh_act(text,jsonb) from public, anon, authenticated;
grant execute on function public.bh_rev(), public.bh_state() to anon, authenticated;
grant execute on function public.bh_act(text,jsonb) to authenticated;
revoke all on all functions in schema bh from public, anon, authenticated;

insert into bh.items(kind,id,data,at) select 'sl',v.id,jsonb_build_object('page',pg,'pos',ps,'wk',w,'mo',m,'on',true),now()+n*interval '1 second' from (values(1,'A','home','top',120,400),(2,'B','search','top',90,300),(3,'C','search','side',70,240),(4,'D','profile','top',60,200),(5,'E','profile','side',50,170),(6,'F','listing','side',50,170),(7,'G','search','grid',60,200),(8,'H','companies','top',60,200),(9,'I','chat','top',40,130)) v(n,id,pg,ps,w,m);
insert into bh.users(id,name,type,sample,data) values('00000000-0000-4000-8000-000000000001','Kura Supply','org',true,'{"spec":"concrete","city":"tbilisi","vis":"none","pads":false,"about":"სანიმუშო კომპანია: ცემენტი, არმატურა და ხე-ტყე."}'),('00000000-0000-4000-8000-000000000002','Nika’s Electric','org',true,'{"spec":"electric","city":"tbilisi","vis":"none","pads":false,"about":"სანიმუშო კომპანია: ელექტროსამონტაჟო სამუშაოები."}'),('00000000-0000-4000-8000-000000000003','Tile Hall','org',true,'{"spec":"tile","city":"batumi","vis":"none","pads":false,"about":"სანიმუშო კომპანია: ფილა და პარკეტი."}');
insert into bh.items(kind,id,owner,data) select 'l','sample'||n,('00000000-0000-4000-8000-00000000000'||o)::uuid,jsonb_build_object('title',ti,'cat',ca,'type',ty,'price',pr,'city',ci,'desc','','status','active','pkg','std','ph','[]'::jsonb,'views',0,'bumps','[]'::jsonb,'at',n)||case ty when 'material' then jsonb_build_object('unit',un) else jsonb_build_object('pm',un) end from (values(1,1,'ცემენტი M400, 50 კგ','concrete','material',18.5,'tbilisi','pack'),(2,3,'მუხის პარკეტი','tile','material',95,'batumi','m2'),(3,1,'არმატურა 12 მმ','steel','material',2300,'tbilisi','ton'),(4,2,'ელექტრიკოსი','electric','service',55,'tbilisi','hour'),(5,3,'ფილის დაგება','tile','service',800,'kutaisi','project'),(6,1,'ხის ძელი 50×100','lumber','material',14,'rustavi','pcs')) v(n,o,ti,ca,ty,pr,ci,un);
