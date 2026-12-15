-- Separate MQTT task; original upstream lifecycle and Zigbee command handlers remain authoritative.
local cosock=require "cosock"
local socket=cosock.socket
local log=require "log"
local json=require "st.json"
local wire=require "st_mqtt.wire"
local transport=require "st_mqtt.transport"
local model=require "st_mqtt.model"
local M={}
local function failure_kind(err)
 local e=tostring(err)
 for _,code in ipairs({"send_timeout","send_closed","send_failed","short_write","receive_closed","receive_failed","invalid_read_type","PINGRESP timeout","handshake timeout","CONNACK","SUBACK","unexpected packet","packet too large","invalid remaining length","truncated topic","invalid topic","unsupported QoS","truncated packet id","invalid packet id"}) do
  if e:find(code,1,true) then return code end
 end
 return "internal_error"
end
local function protected(fn,...)
 local ok,result=pcall(fn,...)
 if not ok then log.warn("ST Direct: bridge operation failed; original Zigbee operation retained") end
 return ok,result
end
local function config(d)
 local p=d.preferences or {}
 if p.stMqttMaster~=true then return nil end
 local port=tonumber(p.stMqttPort)
 if not wire.private_ipv4(p.stMqttHost) or not port or port<1 or port>65535 or port%1~=0 or type(p.stMqttUser)~="string" or p.stMqttUser=="" or type(p.stMqttPass)~="string" or p.stMqttPass=="" or not model.safe_token(p.stMqttSite) then return false end
 return {host=p.stMqttHost,port=port,user=p.stMqttUser,password=p.stMqttPass,site=p.stMqttSite}
end
local function same(a,b)
 if not a or not b then return a==b end
 return a.host==b.host and a.port==b.port and a.user==b.user and a.password==b.password and a.site==b.site
end
local function exported(d) return (d.preferences or {}).stMqttExport~=false end
local function caps_of(comp)
 local caps={}
 for k,v in pairs(comp.capabilities or {}) do
  if type(v)=="table" and v.id then caps[v.id]=true elseif type(k)=="string" then caps[k]=true end
 end
 return caps
end
local function trackable(s,d)
 if not model.safe_token(d.id) then return false end
 if type(d.parent_assigned_child_key)~="string" then return true end
 -- Official switch subdrivers can expose a separate child device for each gang.
 local main=d.profile and d.profile.components and d.profile.components.main
 return s.inject and s.family=="st-zigbee-switch" and main and caps_of(main).switch
end
local function category(comp)
 for _,c in pairs(comp.categories or {}) do if type(c)=="table" and c.name then return c.name elseif type(c)=="string" then return c end end
end
local function client_id(prefix)
 local h=7
 for i=1,#prefix do h=(h*131+prefix:byte(i))%2147483647 end
 return string.format("std-%08x",h)
end
local function put(c,t,v,retain)
 if c and c.ready and not c.cancel then
  local old=c.pending[t]
  c.sequence=(c.sequence or 0)+1
  c.pending[t]={value=v,retain=retain~=false,seq=old and old.seq or c.sequence}
  transport.signal(c.wake)
 end
end
local function current(s,c) return s.session==c and c.ready and not c.cancel and not c.stopping end
-- Read-only diagnostics for the two exact HOBEIAN TS0601 fingerprints.
-- These models have no documented measured-distance DP. Never label raw data as metres.
local radar_known={
 ["_TZE200_rhgsbacq"]={[1]=true,[2]=true,[101]=true,[102]=true,[104]=true,[105]=true,[106]=true,[107]=true,[108]=true,[109]=true,[110]=true,[111]=true},
 ["_TZE200_y8jijhba"]={[1]=true,[2]=true,[102]=true,[106]=true,[107]=true,[108]=true,[110]=true},
}
local radar_commands={[1]=true,[2]=true,[5]=true,[6]=true}
local function radar_mapping(d)
 if type(d.get_model)~="function" or type(d.get_manufacturer)~="function" or d:get_model()~="TS0601" then return nil end
 return radar_known[d:get_manufacturer()]
end
-- RADAR_QUERY_BEGIN
-- Query only through the pinned wonjj protocol and only on the two exact devices.
local function radar_query_supported(s,d)
 return s.family=="ef00-presence-general-2" and s.radar_capture and radar_mapping(d)~=nil
end
local function radar_attributes(c,e,rec)
 if not e.config.json_attributes_topic then return end
 local attrs={last_report_at=rec.radar_report_at or "none",last_query_at=rec.radar_query_at or "none",query_status=rec.radar_query_status or "not requested",datapoints=rec.radar_values or {}}
 put(c,e.config.json_attributes_topic,json.encode(attrs))
end
-- RADAR_QUERY_END
local function radar_report(s,d,rx)
 local known=radar_mapping(d)
 if not known then return end
 local body=rx and rx.body
 local cmd=body and body.zcl_header and body.zcl_header.cmd
 if not cmd or not radar_commands[cmd.value] then return end
 local raw=body.zcl_body and body.zcl_body.body_bytes
 -- Tuya report: two status/transaction bytes, then ID/type/big-endian length/value.
 if type(raw)~="string" or #raw<6 or #raw>1024 then return end
 local entries={}
-- RADAR_QUERY_BEGIN
 local values={}
-- RADAR_QUERY_END
 local i=3
 while i<=#raw do
  if i+3>#raw then return end
  local dp,dt,hi,lo=raw:byte(i,i+3)
  local len=hi*256+lo
  if i+3+len>#raw then return end
  local hex=raw:sub(i+4,i+3+len):gsub(".",function(x)return string.format("%02X",x:byte())end)
  entries[#entries+1]=string.format("DP%d/type%d=%s%s",dp,dt,hex,known[dp] and "" or " (unknown)")
-- RADAR_QUERY_BEGIN
  values["DP"..dp]={datatype=dt,hex=hex,unknown=not known[dp]}
-- RADAR_QUERY_END
  i=i+4+len
 end
 if #entries==0 then return end
 local report=table.concat(entries,"; ")
 log.info("ST Direct radar DP "..d.id..": "..report)
 local rec=s.devices[d.id]
 if not rec or rec.device~=d or not exported(d) then return end
 rec.radar_state=#report<=255 and report or report:sub(1,252).."..."
-- RADAR_QUERY_BEGIN
 rec.radar_values=rec.radar_values or {}
 for key,value in pairs(values) do rec.radar_values[key]=value end
 rec.radar_report_at=os.date("!%Y-%m-%dT%H:%M:%SZ")
-- RADAR_QUERY_END
 local c=s.session
 if c and current(s,c) then
  for _,e in pairs(rec.entities or {}) do
   if e.component=="main" and e.config.state_topic==e.base.."/state/radar_dp" then
    put(c,e.config.state_topic,rec.radar_state)
-- RADAR_QUERY_BEGIN
    radar_attributes(c,e,rec)
-- RADAR_QUERY_END
   end
  end
 end
end
local function describe(s,c,d,rec)
 local out={}
 for key,comp in pairs(d.profile.components or {}) do
  local id=comp.id or key
  if model.safe_token(id) then
   local caps=caps_of(comp)
   if id=="main" and s.radar_capture and radar_mapping(d) then caps.stRadarDiagnostic=true end
-- RADAR_QUERY_BEGIN
   if id=="main" and radar_query_supported(s,d) then caps.stRadarQuery=true end
-- RADAR_QUERY_END
   local entities=model.describe(c.prefix,d.id,id,d.label or d.name or d.id,type(d.get_manufacturer)=="function" and d:get_manufacturer() or nil,type(d.get_model)=="function" and d:get_model() or nil,caps,s.handlers,rec.hook,category(comp) or (s.family:find("lights",1,true) and "Light" or s.family:find("plugs",1,true) and "SmartPlug" or nil))
   if entities.shade then
    local allowed=d:get_latest_state(id,"windowShade","supportedWindowShadeCommands")
    if type(allowed)=="table" and #allowed>0 then
     local pause=false;for _,v in ipairs(allowed) do if v=="pause" then pause=true end end
     if not pause then entities.shade.config.payload_stop="" end
    end
   end
   for _,e in pairs(entities) do out[e.topic]=e;e.component=id;e.caps=caps end
  end
 end
 return out
end
local function owned_topic(c,d,t)
 local token="std_"..c.prefix:gsub("/","_").."_"..d.id.."_"
 if type(t)~="string" then return false end
 local id=t:match("^homeassistant/[%w_]+/([^/]+)/config$")
 return id~=nil and id:sub(1,#token)==token
end
local function remove_topics(c,topics)
 for topic,_ in pairs(topics or {}) do put(c,topic,"",true) end
end
local function register(s,c,d,rec)
 if not current(s,c) then return end
 if rec.prefix~=c.prefix then rec.entities={};rec.colors={};rec.prefix=c.prefix end
 local old=d:get_field("st_direct_discovery")
 if type(old)=="table" and old.prefix==c.prefix and type(old.topics)=="table" then
  for _,t in ipairs(old.topics) do
   if owned_topic(c,d,t) then rec.previous=rec.previous or {};rec.previous[t]=true end
  end
 end
 if not exported(d) then
  put(c,c.prefix.."/"..d.id.."/available","offline")
  remove_topics(c,rec.entities);remove_topics(c,rec.previous);rec.entities={};rec.previous=nil;d:set_field("st_direct_discovery",{prefix=c.prefix,topics={}},{persist=true});return
 end
 local next_entities=describe(s,c,d,rec)
 for t in pairs(rec.entities or {}) do if not next_entities[t] then put(c,t,"") end end
 for t in pairs(rec.previous or {}) do if not next_entities[t] then put(c,t,"") end end
 rec.previous=nil;rec.entities=next_entities
 for t,e in pairs(next_entities) do
  if s.tombstones[c.prefix] then s.tombstones[c.prefix][t]=nil end
  put(c,t,json.encode(e.config))
  if e.config.state_topic==e.base.."/state/radar_dp" then
   put(c,e.config.state_topic,rec.radar_state or "No report received")
-- RADAR_QUERY_BEGIN
   radar_attributes(c,e,rec)
-- RADAR_QUERY_END
  end
 end
 local topics={};for t in pairs(next_entities) do topics[#topics+1]=t end;table.sort(topics)
 local prior=d:get_field("st_direct_discovery")
 if type(prior)~="table" or prior.prefix~=c.prefix or table.concat(prior.topics or {},"|")~=table.concat(topics,"|") then d:set_field("st_direct_discovery",{prefix=c.prefix,topics=topics},{persist=true}) end
end
local function update_state(s,c,d,rec,component,cap,attr,value,unit)
 if not current(s,c) or not exported(d) or s.devices[d.id]~=rec then return end
 for _,e in pairs(rec.entities or {}) do
  if e.component==component then
   if cap=="button" and attr=="button" and e.config.state_topic and e.config.device_class=="button" then
    local v=model.state("button",value)
    if v and #c.events<128 then c.events[#c.events+1]={topic=e.base.."/state/button",value=json.encode({event_type=v}),id=d.id,at=socket.gettime()};transport.signal(c.wake) end
   end
   for field,spec in pairs(e.reads) do
    if spec[1]==cap and spec[2]==attr then
     if field=="hue" or field=="saturation" then
      rec.colors[component]=rec.colors[component] or {}
      local color=rec.colors[component];color[field]=model.num(value,0,100)
      if color.hue and color.saturation then put(c,e.base.."/state/hs",string.format("%.3f,%.3f",color.hue*3.6,color.saturation)) end
     else
      local v=model.state(field,value,unit)
      if v~=nil then put(c,e.base.."/state/"..field,v)
      elseif field=="shade" and value=="unknown" then put(c,e.base.."/state/shade","None") end
     end
    end
   end
  end
 end
end
local function snapshot(s,c,d,rec)
 if not current(s,c) or s.devices[d.id]~=rec or not exported(d) then return end
 local healthy=true
 for _,e in pairs(rec.entities or {}) do
  for _,spec in pairs(e.reads) do
   local ok,v,state=pcall(d.get_latest_state,d,e.component,spec[1],spec[2])
   if not ok then healthy=false
   elseif v~=nil then
    if not protected(update_state,s,c,d,rec,e.component,spec[1],spec[2],v,type(state)=="table" and state.unit or nil) then healthy=false end
   end
  end
 end
 return healthy
end
local function refresh(s,c,d,rec,rebuild)
 if not current(s,c) then return end
 if rebuild then rec.rebuild_epoch=c.epoch end
 if rec.snapshot_pending==c.epoch then
  if socket.gettime()-(rec.snapshot_at or 0)>45 then put(c,c.prefix.."/"..d.id.."/available","offline") end
  return
 end
 local epoch=c.epoch
 rec.snapshot_pending=epoch;rec.snapshot_at=socket.gettime()
 local ok=pcall(function() d.thread:queue_event(function()
  if rec.snapshot_pending==epoch then rec.snapshot_pending=nil end
  if not current(s,c) or c.epoch~=epoch or s.devices[d.id]~=rec then return end
  local good,healthy=protected(function()
   if rec.rebuild_epoch==epoch then
    register(s,c,d,rec)
    rec.rebuild_epoch=nil
   end
   return snapshot(s,c,d,rec)
  end)
  if current(s,c) and c.epoch==epoch and exported(d) and next(rec.entities) then
   put(c,c.prefix.."/"..d.id.."/available",good and healthy and "online" or "offline")
  end
 end) end)
 if not ok and rec.snapshot_pending==epoch then
  rec.snapshot_pending=nil
  put(c,c.prefix.."/"..d.id.."/available","offline")
 end
end
local function hook_device(s,d,rec)
 -- The SDK routes main and component events through this method. Device objects
 -- are read-only; extend_device installs the override on this instance.
 local original=d.emit_component_event
 if type(original)~="function" or type(d.extend_device)~="function" then return false end
 local function emit(self,...)
  local result=table.pack(original(self,...))
  local event=result[1]
  if type(event)=="table" and type(event.state)=="table" then
   protected(function()
    local c=s.session
    if c and current(s,c) then
     update_state(s,c,d,rec,event.component_id,event.capability_id,event.attribute_id,event.state.value,event.state.unit)
    end
   end)
  end
  return table.unpack(result,1,result.n)
 end
 return pcall(d.extend_device,d,"emit_component_event",emit)
end
local function incoming(s,c,t,payload,retained)
 if retained or not current(s,c) then return end
 if t=="homeassistant/status" then
  if payload=="online" then for _,rec in pairs(s.devices) do refresh(s,c,rec.device,rec,true) end end
  return
 end
 if t:sub(1,#c.prefix+1)~=c.prefix.."/" then return end
 local id,component,field=t:sub(#c.prefix+2):match("^([^/]+)/([^/]+)/cmd/([^/]+)$")
 if not id or not model.safe_token(component) then return end
 local rec=s.devices[id];local d=rec and rec.device
 if not d or not exported(d) then return end
 local supported=false
 for _,e in pairs(rec.entities or {}) do if e.component==component and e.commands[field] then supported=true;break end end
 if not supported then return end
 local expires=socket.gettime()+2;local epoch=c.epoch
 d.thread:queue_event(function()
  if socket.gettime()>expires or not current(s,c) or c.epoch~=epoch or s.devices[id]~=rec or not exported(d) then return end
  protected(function()
   local comp=d.profile.components[component]
   if not comp then return end
-- RADAR_QUERY_BEGIN
   if field=="radar_query" then
    if payload~="PRESS" or component~="main" or not radar_query_supported(s,d) then return end
    local now=socket.gettime()
    if rec.radar_query_time and now-rec.radar_query_time<30 then return end
    rec.radar_query_time=now
    rec.radar_query_at=os.date("!%Y-%m-%dT%H:%M:%SZ")
    local ok,sent=pcall(function()
     return require("protocol.tuya").send_state_request(d,0x03)
    end)
    rec.radar_query_status=ok and sent==true and "sent; response not guaranteed" or "send failed"
    log.info("ST Direct radar query "..d.id..": "..rec.radar_query_status)
    for _,e in pairs(rec.entities) do
     if e.component=="main" and e.config.state_topic==e.base.."/state/radar_dp" then radar_attributes(c,e,rec) end
    end
    return
   end
-- RADAR_QUERY_END
   local cmd=model.command(caps_of(comp),s.handlers,field,payload)
   if not cmd then return end
   if cmd.command=="pause" then
    local allowed=d:get_latest_state(component,"windowShade","supportedWindowShadeCommands")
    if type(allowed)=="table" and #allowed>0 then
     local found=false;for _,v in ipairs(allowed) do if v=="pause" then found=true end end
     if not found then return end
    end
   end
   cmd.component=component
   if s.inject then
    -- The SDK resolves the actual matching subdriver and translates named_args.
    local owned=false
    for _,known in ipairs(s.driver:get_devices()) do if known.id==d.id then owned=true;break end end
    if not owned then return end
    local dispatch=s.driver.capability_dispatcher
    if dispatch and type(dispatch.can_handle)=="function" then
     local can=dispatch:can_handle(s.driver,d,cmd)
     if not can then return end
    end
    s.driver:inject_capability_command(d,{capability=cmd.capability,command=cmd.command,component=component,named_args=cmd.args})
   else s.handlers[cmd.capability][cmd.command](s.driver,d,cmd) end
  end)
 end)
end
local function send_pending(c,sock)
 local queue={}
 for t,m in pairs(c.pending) do
  local p=t:sub(-10)=="/available" and (m.value=="offline" and 1 or 3) or 2
  queue[#queue+1]={t=t,m=m,p=p}
 end
 table.sort(queue,function(a,b) return a.p<b.p or (a.p==b.p and a.m.seq<b.m.seq) end)
 local n,i=0,1
 local function send_item(q)
  if c.cancel or c.pending[q.t]~=q.m then return end
  transport.send(sock,wire.publish(q.t,q.m.value,q.m.retain));n=n+1
  local latest=c.pending[q.t]
  if latest==q.m then c.pending[q.t]=nil
  elseif latest then c.sequence=c.sequence+1;latest.seq=c.sequence end
 end
 local function events(limit)
  while #c.events>0 and n<limit and not c.cancel do
   local ev=table.remove(c.events,1)
   if socket.gettime()-ev.at<=5 then
    transport.send(sock,wire.publish(ev.topic,ev.value,false));n=n+1
   end
  end
 end
 while queue[i] and queue[i].p==1 and n<4 do send_item(queue[i]);i=i+1 end
 events(2)
 while queue[i] and n<4 do send_item(queue[i]);i=i+1 end
 events(4)
end
local function run_session(s,c,sock)
 sock:settimeout(5);assert(sock:connect(c.config.host,c.config.port))
 if c.cancel then return end
 transport.send(sock,wire.connect(client_id(c.prefix),c.config.user,c.config.password,c.prefix.."/availability"))
 sock:settimeout(0.2)
 c.wake=transport.open_wake(socket)
 local buf,phase,deadline="",1,socket.gettime()+10
 local ping,pong,heartbeat,next_snapshot=0,nil,0,0
 local boot,boot_index,connected_at=nil,1,nil
 while not c.cancel do
  c.progress=socket.gettime()
  if c.stopping then
   send_pending(c,sock)
   if not next(c.pending) or socket.gettime()>c.stop_deadline then c.cancel=true;break end
  end
  local data=transport.wait(socket,sock,c.wake,0.2,phase==3 and not boot and (c.stopping or next(c.pending) or #c.events>0))
  if c.cancel then break end
  if #data>0 then buf=buf..data end
  while true do
   local h,b,rest=wire.pop(buf)
   if not h then break end
   buf=rest
   if phase==1 then
    assert(h==0x20 and #b==2 and b:byte(1)==0 and b:byte(2)==0,"CONNACK")
    transport.send(sock,wire.subscribe(c.prefix.."/+/+/cmd/+","homeassistant/status"));phase=2;deadline=socket.gettime()+10
   elseif phase==2 then
    assert(h==0x90 and #b==4 and b:sub(1,2)==wire.u16(1) and b:byte(3)<=1 and b:byte(4)<=1,"SUBACK")
    phase=3;c.ready=true;connected_at=socket.gettime()
    -- Keep group offline until paced device initialization has completed.
    boot={};for id in pairs(s.devices) do boot[#boot+1]=id end;table.sort(boot)
    transport.send(sock,wire.publish(c.prefix.."/availability","offline",true))
    ping=socket.gettime()+10;heartbeat=0;next_snapshot=socket.gettime()+30
   elseif math.floor(h/16)==3 then
    local t,v,id,retained=wire.decode_publish(h,b)
    local duplicate=false
    if id then
     local previous=c.received[id]
     duplicate=math.floor(h/8)%2==1 and previous and previous.topic==t and previous.payload==v
     if not duplicate then
      c.received[id]={topic=t,payload=v}
      c.received_order[#c.received_order+1]={id=id,value=c.received[id]}
      if #c.received_order>128 then local old=table.remove(c.received_order,1);if c.received[old.id]==old.value then c.received[old.id]=nil end end
     end
     transport.send(sock,wire.puback(id))
    end
    if not duplicate then protected(incoming,s,c,t,v,retained) end
   elseif h==0xD0 and #b==0 then pong=nil
   else error("unexpected packet") end
  end
  local now=socket.gettime()
  if phase~=3 then assert(now<deadline,"handshake timeout")
  else
   if pong and now>=pong then error("PINGRESP timeout") end
   if not pong and now>=ping then transport.send(sock,wire.frame(0xC0,""));pong=now+8;ping=now+10 end
   if boot then
    local id=boot[boot_index]
    if id then
     local rec=s.devices[id]
     if rec then
      transport.send(sock,wire.publish(c.prefix.."/"..id.."/available","offline",true))
      refresh(s,c,rec.device,rec,true)
     end
     boot_index=boot_index+1
     socket.sleep(0.02)
    else
     for t in pairs(s.tombstones[c.prefix] or {}) do put(c,t,"") end
     transport.send(sock,wire.publish(c.prefix.."/availability","online",true))
     boot=nil;next_snapshot=now+30
     log.info("ST Direct MQTT connected")
    end
   else
    if now-connected_at>=30 then c.was_ready=true end
    if now>=heartbeat then transport.send(sock,wire.publish(c.prefix.."/heartbeat",tostring(os.time()),false));heartbeat=now+15 end
    send_pending(c,sock)
    if now>=next_snapshot then
     for _,rec in pairs(s.devices) do refresh(s,c,rec.device,rec,false) end
     next_snapshot=now+30
    end
   end
  end
 end
 if c.ready then transport.send(sock,wire.publish(c.prefix.."/availability","offline",true));transport.send(sock,wire.frame(0xE0,"")) end
end
local function run(s,c)
 local delay=1
 while not c.cancel and not c.stopping do
  c.progress=socket.gettime()
  c.ready=false;c.was_ready=false;c.pending={};c.events={};c.epoch={};c.received={};c.received_order={};c.sequence=0
  local sock=socket.tcp();c.sock=sock
  if sock then
   local ok,err=pcall(run_session,s,c,sock)
   transport.close_wake(c.wake);c.wake=nil
   pcall(function() sock:close() end);c.sock=nil
   if not ok and not c.cancel then log.warn("ST Direct MQTT disconnected: "..failure_kind(err).."; reconnecting") end
   if c.stopping then c.cancel=true end
  end
  c.ready=false
  if c.was_ready then delay=1 end
  local until_time=socket.gettime()+delay
  while not c.cancel and socket.gettime()<until_time do c.progress=socket.gettime();socket.sleep(0.25) end
  delay=math.min(30,delay*2)
 end
end
local function reconfigure(s)
 local chosen,invalid=nil,false
 for _,rec in pairs(s.devices) do
  local p=config(rec.device)
  if p==false or (p and chosen and not same(p,chosen)) then invalid=true
  elseif p then chosen=p end
 end
 if invalid then chosen=nil;log.warn("ST Direct: invalid or conflicting MQTT settings; MQTT disabled") end
 if same(chosen,s.config) and (not chosen or s.worker or s.starting_generation==s.generation) then return end
 s.config=chosen;s.generation=s.generation+1;local generation=s.generation
 if s.session then
  local old=s.session
  if old.ready then old.stopping=true;old.stop_deadline=socket.gettime()+3;old.events={} else old.cancel=true end
   transport.signal(old.wake)
 end
 if not chosen then return end
 s.starting_generation=generation;s.starting_at=socket.gettime()
 local spawned=pcall(cosock.spawn,function()
  while s.worker do socket.sleep(0.25) end
  if generation~=s.generation then return end
  local c={config=chosen,prefix="st-direct/"..chosen.site.."/"..s.family,ready=false,pending={},events={},progress=socket.gettime()}
  s.worker=c;s.session=c;s.starting_generation=nil
  local ok,err=pcall(run,s,c)
  if s.session==c then s.session=nil end
  if s.worker==c then s.worker=nil end
  if not ok then log.warn("ST Direct worker ended: "..failure_kind(err)) end
 end,"st-direct-mqtt")
 if not spawned and s.starting_generation==generation then s.starting_generation=nil end
end
local function watchdog(s)
 local c=s.worker
 if c and socket.gettime()-c.progress>40 then
  c.cancel=true;c.ready=false
  if c.sock then pcall(function() c.sock:close() end) end
 elseif not c then
  if s.starting_generation and socket.gettime()-(s.starting_at or 0)>40 then s.starting_generation=nil end
  reconfigure(s)
 end
end
local function start_watchdog(s,driver)
 if not s.watchdog and type(driver.call_on_schedule)=="function" then
  s.watchdog=pcall(function() driver:call_on_schedule(5,function() protected(watchdog,s) end,"st-direct-watchdog") end)
 end
end
local function track(s,driver,d)
 if not trackable(s,d) then return end
 s.driver=driver;start_watchdog(s,driver)
 local rec=s.devices[d.id]
 if not rec or rec.device~=d then
  rec={device=d,entities={},colors={}}
  s.devices[d.id]=rec;rec.hook=hook_device(s,d,rec)
  if not rec.hook then log.warn("ST Direct: event hook unavailable; using cached-state snapshots (buttons disabled)") end
 end
 reconfigure(s)
 local c=s.session
 if c and current(s,c) then refresh(s,c,d,rec,true) end
end
local function removed(s,d)
 local rec=s.devices[d.id]
 if not rec then return end
 local c=s.session
 if c then
  local tomb=s.tombstones[c.prefix] or {};s.tombstones[c.prefix]=tomb
  if rec.prefix==c.prefix then for t in pairs(rec.entities) do tomb[t]=true;put(c,t,"") end end
  local old=d:get_field("st_direct_discovery")
  if type(old)=="table" and old.prefix==c.prefix then for _,t in ipairs(old.topics or {}) do if owned_topic(c,d,t) then tomb[t]=true;put(c,t,"") end end end
  put(c,c.prefix.."/"..d.id.."/available","offline")
  for i=#c.events,1,-1 do if c.events[i].id==d.id then table.remove(c.events,i) end end
 end
 s.devices[d.id]=nil;reconfigure(s)
end
function M.wrap(template,family)
 assert(model.safe_token(family))
 local s={family=family,handlers=template.capability_handlers,devices={},tombstones={},generation=0}
 -- Existing EF00 handlers remain authoritative; only inspect incoming reports.
 local cluster=template.zigbee_handlers and template.zigbee_handlers.cluster
 local ef00=cluster and cluster[0xEF00]
 if type(ef00)=="table" then
  for cmd in pairs(radar_commands) do
   local original=ef00[cmd]
   if type(original)=="function" then
    ef00[cmd]=function(driver,d,rx,...)
     protected(radar_report,s,d,rx)
     return original(driver,d,rx,...)
    end
    s.radar_capture=true
   end
  end
 end
 local life=template.lifecycle_handlers or {};template.lifecycle_handlers=life
 for _,name in ipairs({"init","added","driverSwitched","infoChanged"}) do
  local original=life[name]
  life[name]=function(driver,d,...)
   local result
   if original then result=table.pack(original(driver,d,...)) else result={n=0} end
   protected(track,s,driver,d)
   return table.unpack(result,1,result.n)
  end
 end
 local original=life.removed
 life.removed=function(driver,d,...)
  protected(removed,s,d)
  if original then return original(driver,d,...) end
 end
 return s
end
-- TS011F polling variant: cached snapshots cannot replace a physical ZCL read.
-- Keep this narrow: other TS011F variants and sleeping sensors may report normally.
local function poll_power(s,d,rec)
 if s.family~="st-zigbee-switch" or not rec or rec.power_pending or s.missing[d.id] then return end
 if type(d.parent_assigned_child_key)=="string" or type(d.get_manufacturer)~="function" or type(d.get_model)~="function" then return end
 if d:get_model()~="TS011F" or d:get_manufacturer()~="_TZ3000_5f43h46b" then return end
 local main=d.profile and d.profile.components and d.profile.components.main
 if not main or not caps_of(main).powerMeter then return end
 rec.power_pending=true
 local ok=pcall(function()
  d.thread:queue_event(function()
   rec.power_pending=nil
   if s.devices[d.id]~=rec or s.missing[d.id] then return end
   protected(function()
    local em=require("st.zigbee.zcl.clusters").ElectricalMeasurement
    if d:supports_server_cluster(em.ID) then
     d:send_to_component("main",em.attributes.ActivePower:read(d))
    end
   end)
  end)
 end)
 if not ok then rec.power_pending=nil end
end
-- TUYA_POWER_RESTORE_BEGIN
-- Explicit opt-in, only the reviewed TS011F fingerprint. No relay commands.
local restore_values={off=0,on=1,restore=2}
local restore_field="st_direct_power_restore_submitted"
local function power_restore(s,d,rec)
 if s.family~="st-zigbee-switch" or not rec or s.missing[d.id] then return end
 if type(d.parent_assigned_child_key)=="string" or type(d.get_manufacturer)~="function" or type(d.get_model)~="function" then return end
 if d:get_model()~="TS011F" or d:get_manufacturer()~="_TZ3000_5f43h46b" then return end
 local main=d.profile and d.profile.components and d.profile.components.main
 if not main or not caps_of(main).switch or not caps_of(main).powerMeter then return end
 local wanted=(d.preferences or {}).stPowerRestore
 if wanted~="unchanged" and restore_values[wanted]==nil then return end
 if rec.restore_seen==wanted then return end
 rec.restore_seen=wanted
 if wanted~="unchanged" and d:get_field(restore_field)==wanted then return end
 local ok=pcall(function()
  d.thread:queue_event(function()
   if s.devices[d.id]~=rec or s.missing[d.id] or (d.preferences or {}).stPowerRestore~=wanted then return end
   local sent,err=pcall(function()
    if wanted=="unchanged" then d:set_field(restore_field,"unchanged",{persist=true});return end
    if not d:supports_server_cluster(0x0006) then error("missing OnOff") end
    local cb=require "st.zigbee.cluster_base"
    local dt=require "st.zigbee.data_types"
    d:send_to_component("main",cb.write_attribute(d,dt.ClusterId(0x0006),dt.AttributeId(0x8002),dt.Enum8(restore_values[wanted])))
    d:set_field(restore_field,wanted,{persist=true})
    log.info("ST Direct TS011F power restore write submitted: "..wanted.." (not verified)")
   end)
   if not sent then log.warn("ST Direct TS011F power restore write failed; select unchanged then desired setting to retry") end
  end)
 end)
 if not ok then log.warn("ST Direct TS011F power restore queue failed; change setting to retry") end
end
-- TUYA_POWER_RESTORE_END
-- SDK adapter deliberately does not replace lifecycle handlers or default/subdriver dispatch.
-- Poll only the local driver inventory; no cloud API. Missing devices are removed after two complete scans.
function M.attach(driver,family)
 assert(model.safe_token(family))
 assert(type(driver.inject_capability_command)=="function","SDK command injection unavailable")
 local supported={}
 local noop=function() end
 for cap,names in pairs({
  switch={"on","off"},switchLevel={"setLevel"},windowShade={"open","close","pause"},
  windowShadeLevel={"setShadeLevel"},colorControl={"setColor"},colorTemperature={"setColorTemperature"}
 }) do
  supported[cap]={};for _,name in ipairs(names) do supported[cap][name]=noop end
 end
 local s={family=family,handlers=supported,devices={},tombstones={},generation=0,inject=true,driver=driver,missing={},scan_busy=false}
 -- The SDK adapter may expose a dispatcher before run(). If it does not,
 -- keep the existing driver untouched and do not advertise the diagnostic.
 local dispatcher=driver.zigbee_message_dispatcher
 if dispatcher and type(dispatcher.dispatch)=="function" then
  local original=dispatcher.dispatch
  s.radar_capture=pcall(function()
   dispatcher.dispatch=function(self,drv,d,rx,...)
    protected(function()
     local cluster=rx and rx.address_header and rx.address_header.cluster
     if cluster and cluster.value==0xEF00 then radar_report(s,d,rx) end
    end)
    return original(self,drv,d,rx,...)
   end
  end)
 end
 local function signature(d)
  local p=d.preferences or {};local keys={}
  for k,comp in pairs(d.profile.components or {}) do
   local c=caps_of(comp);local names={};for name in pairs(c) do names[#names+1]=name end;table.sort(names)
   keys[#keys+1]=tostring(k)..":"..table.concat(names,",")
  end
  table.sort(keys)
  return table.concat(keys,";").."|"..tostring(d.profile.id).."|"..tostring(d.label).."|"..tostring(p.stMqttExport)
 end
 local function scan()
  local list=driver:get_devices()
  if type(list)~="table" then return end
  local seen={}
  for _,d in ipairs(list) do
   if trackable(s,d) then
    seen[d.id]=true;s.missing[d.id]=nil
    local rec=s.devices[d.id];local sig=signature(d)
    if not rec or rec.device~=d or rec.signature~=sig then
     local first=not rec or rec.device~=d
     track(s,driver,d)
     if s.devices[d.id] then
      s.devices[d.id].signature=sig
      if first then protected(poll_power,s,d,s.devices[d.id]) end
     end
    end
-- TUYA_POWER_RESTORE_BEGIN
    if s.devices[d.id] then protected(power_restore,s,d,s.devices[d.id]) end
-- TUYA_POWER_RESTORE_END
   end
  end
  local absent={}
  for id,rec in pairs(s.devices) do
   if not seen[id] then
    s.missing[id]=(s.missing[id] or 0)+1
    if s.missing[id]>=2 then absent[#absent+1]=rec.device end
   end
  end
  for _,d in ipairs(absent) do removed(s,d);s.missing[d.id]=nil end
  reconfigure(s)
 end
 start_watchdog(s,driver)
 driver:call_on_schedule(3,function() protected(scan) end,"st-direct-inventory")
 if family=="st-zigbee-switch" then
  driver:call_on_schedule(10,function()
   for _,rec in pairs(s.devices) do protected(poll_power,s,rec.device,rec) end
  end,"st-direct-ts011f-power")
 end
 return s
end
return M
