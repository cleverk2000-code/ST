-- Independent deterministic mock of device threads and a fragmented MQTT broker.
-- No Samsung SDK is claimed here; tests exercise the exact bridge module.
local now,workers,devices,sent,connections=0,{},{},{},{}
local wire=dofile("direct/lua/wire.lua")
for _,m in ipairs({"wire","transport","model","bridge"}) do
 package.preload["st_mqtt."..m]=function() return dofile("direct/lua/"..m..".lua") end
end
local function json_value(v)
 local t=type(v)
 if t=="string" then return string.format("%q",v) end
 if t=="number" or t=="boolean" then return tostring(v) end
 if t~="table" then return "null" end
 local parts={}
 for k,x in pairs(v) do parts[#parts+1]=tostring(k)..":"..json_value(x) end
 table.sort(parts);return "{"..table.concat(parts,",").."}"
end
package.preload["st.json"]=function() return {encode=json_value} end
package.preload["log"]=function() return {warn=function()end,info=function()end} end
local function push(sock,data) sock.rx=sock.rx..data end
local socket={}
function socket.gettime()return now end
function socket.sleep(n)now=now+n;coroutine.yield()end
function socket.tcp()
 local s={rx="",closed=false}
 connections[#connections+1]=s
 function s:settimeout()end
 function s:connect(host,port) assert(host=="192.168.0.19" and port==1883);return true end
 function s:send(data)
  local h,b,r=wire.pop(data);assert(h and r=="")
  local kind=math.floor(h/16)
  if kind==1 then push(self,string.char(0x20,2,0,0))
  elseif kind==8 then push(self,string.char(0x90,4,0,1,1,1))
  elseif kind==12 then push(self,string.char(0xD0,0))
  elseif kind==3 then
   local t,v,_,retain=wire.decode_publish(h,b)
   sent[#sent+1]={topic=t,payload=v,retain=retain}
  end
  return #data
 end
 function s:receive(n)
  assert(n==1)
  if self.closed then return nil,"closed" end
  if #self.rx>0 then local b=self.rx:sub(1,1);self.rx=self.rx:sub(2);return b end
  now=now+0.05;coroutine.yield()
  if self.closed then return nil,"closed" end
  return nil,"timeout"
 end
 function s:close()self.closed=true end
 return s
end
package.preload["cosock"]=function()return {socket=socket,spawn=function(fn)workers[#workers+1]=coroutine.create(fn)end}end
local function pump(n)
 for _=1,n or 1 do
  for _,co in ipairs(workers) do
   if coroutine.status(co)~="dead" then local ok,err=coroutine.resume(co);assert(ok,err) end
  end
 end
end
local function drain(d)
 while #d.jobs>0 do local fn=table.remove(d.jobs,1);fn()end
end
local function event(cap,attr,v,unit)
 return {capability_id=cap,attribute_id=attr,state={value=v,unit=unit}}
end
local function device(id,master,components)
 local d={id=id,label=id,preferences={stMqttMaster=master,stMqttExport=true,stMqttHost="192.168.0.19",stMqttPort=1883,stMqttUser="test",stMqttPass="test",stMqttSite="home"},profile={components=components},jobs={},store={},states={},original_events=0}
 d.thread={queue_event=function(_,fn)d.jobs[#d.jobs+1]=fn end}
 function d:get_field(k)return self.store[k]end
 function d:set_field(k,v)self.store[k]=v end
 function d:get_manufacturer()return "Test" end
 function d:get_model()return "TS" end
 function d:get_latest_state(c,cap,a)local st=self.states[c.."/"..cap.."/"..a];return st and st.value,st end
 function d:emit_component_event(c,e)
  self.original_events=self.original_events+1
  self.states[c.id.."/"..e.capability_id.."/"..e.attribute_id]=e.state
  e.component_id=c.id
  return e
 end
 function d:emit_event(e)return self:emit_component_event(self.profile.components.main,e)end
 function d:extend_device(name,fn) self[name]=fn end
 return d
end
local function component(id,caps)
 local list={};for _,cap in ipairs(caps)do list[#list+1]={id=cap}end
 return {id=id,capabilities=list}
end
local d1=device("dev-one",true,{main=component("main",{"switch","powerMeter","energyMeter","button"}),switch2=component("switch2",{"switch"})})
local d2=device("dev-two",false,{main=component("main",{"windowShade","windowShadeLevel","battery"})})
d1:emit_event(event("switch","switch","off"))
d1:emit_component_event(d1.profile.components.switch2,event("switch","switch","off"))
d1:emit_event(event("powerMeter","power",12,"W"))
d2:emit_event(event("windowShade","windowShade","open"))
d2:emit_event(event("windowShadeLevel","shadeLevel",100,"%"))
local calls,original_inits,original_removed={},0,0
local function command(_,d,c)
 calls[#calls+1]={id=d.id,component=c.component,command=c.command}
end
local template={lifecycle_handlers={init=function()original_inits=original_inits+1 end,removed=function()original_removed=original_removed+1 end},capability_handlers={switch={on=command,off=command},windowShade={open=command,close=command,pause=command},windowShadeLevel={setShadeLevel=command}}}
local bridge=require"st_mqtt.bridge"
local runtime=bridge.wrap(template,"test")
local drv={}
template.lifecycle_handlers.init(drv,d1)
template.lifecycle_handlers.init(drv,d2)
assert(original_inits==2)
local root="st-direct/home/test"
local function count(t,v)
 local n=0;for _,x in ipairs(sent)do if x.topic==t and (v==nil or x.payload==v)then n=n+1 end end;return n
end
local function flush()drain(d1);drain(d2);pump(8)end
pump(6);flush()
assert(runtime.session and runtime.session.ready)
assert(#connections==1,"one connection for both devices")
assert(count(root.."/dev-one/main/state/switch","OFF")>0)
assert(count(root.."/dev-two/main/state/shade","open")>0)
assert(count(root.."/dev-one/main/state/power","12")>0)
local function cmd(topic,payload,header,id)
 local sock=connections[#connections]
 push(sock,wire.frame(header or 0x30,wire.str(topic)..(id and wire.u16(id) or "")..payload))
 pump(6)
end
local target=root.."/dev-one/switch2/cmd/switch"
cmd(target,"ON",0x31);flush();assert(#calls==0,"retained command refused")
cmd(target,"toggle");flush();assert(#calls==0,"invalid command refused")
cmd(target,"ON",0x32,1);flush()
assert(#calls==1 and calls[1].id=="dev-one" and calls[1].component=="switch2" and calls[1].command=="on")
cmd(target,"ON",0x3A,1);flush();assert(#calls==1,"DUP packet refused")
cmd(target,"OFF",0x32,1);flush();assert(#calls==2,"new packet ID reuse accepted")
cmd(root.."/dev-two/main/cmd/shade","CLOSE");flush()
assert(#calls==3 and calls[3].id=="dev-two" and calls[3].command=="close")
-- Same button event twice must be delivered twice, not coalesced or duplicated by nested emit wrappers.
local before=count(root.."/dev-one/main/state/button")
d1:emit_event(event("button","button","pushed"))
d1:emit_event(event("button","button","pushed"))
pump(8);assert(count(root.."/dev-one/main/state/button")==before+2)
-- Delay queued physical action past the permitted deadline.
cmd(target,"ON");now=now+3;flush();assert(#calls==3,"stale queued command refused")
-- Disconnect after accepting a command but before the device thread executes it.
cmd(target,"ON")
local first=connections[#connections];first.closed=true
pump(20);assert(#connections>=2,"reconnect")
flush();assert(#calls==3,"previous MQTT session command refused")
-- Existing device removal deletes only its own discovery configurations.
local removed_topic
for _,x in ipairs(sent)do if x.topic:find("dev%-two") and x.topic:match("^homeassistant/")then removed_topic=x.topic;break end end
assert(removed_topic)
template.lifecycle_handlers.removed(drv,d2);pump(10)
assert(original_removed==1 and count(removed_topic,"")>=1)
cmd(root.."/dev-two/main/cmd/shade","CLOSE");flush();assert(#calls==3)
-- The original device handler remains callable independently of MQTT.
d1.preferences.stMqttMaster=false
template.lifecycle_handlers.infoChanged(drv,d1);pump(15)
assert(count(root.."/availability","offline")>0)
template.capability_handlers.switch.on(drv,d1,{component="main"})
assert(#calls==4)
print("direct runtime simulation passed")

-- Official SDK adapter: polling does not replace lifecycle, command goes through SDK injector.
local sdkdev=device("sdk-device",true,{main=component("main",{"switch","powerMeter"})})
sdkdev:emit_event(event("switch","switch","off"))
local sdklist={sdkdev}
local scheduled,power_tick,watch_tick
local injected={}
local sdk={}
function sdk:get_devices()return sdklist end
function sdk:call_on_schedule(interval,cb) if interval==3 then scheduled=cb elseif interval==10 then power_tick=cb elseif interval==5 then watch_tick=cb else error("unexpected interval") end end
function sdk:inject_capability_command(d,c)injected[#injected+1]={id=d.id,command=c.command,component=c.component,args=c.named_args}end
local sdkstate=bridge.attach(sdk,"st-test")
assert(scheduled and next(sdkstate.devices)==nil)
scheduled();pump(8);drain(sdkdev);pump(8)
assert(sdkstate.session.ready)
local sdkroot="st-direct/home/st-test"
assert(count(sdkroot.."/sdk-device/main/state/switch","OFF")>0)
cmd(sdkroot.."/sdk-device/main/cmd/switch","ON");drain(sdkdev);pump(8)
assert(#injected==1 and injected[1].command=="on" and injected[1].id=="sdk-device")
-- Changing a profile adds a new capability on the existing device.
sdkdev.profile.components.main.capabilities[#sdkdev.profile.components.main.capabilities+1]={id="energyMeter"}
sdkdev:emit_event(event("energyMeter","energy",1.5,"kWh"))
scheduled();drain(sdkdev);pump(8)
assert(count(sdkroot.."/sdk-device/main/state/energy","1.5")>0)
-- A single incomplete inventory scan does not delete the device; confirmed absence does.
sdklist={};scheduled();assert(sdkstate.devices["sdk-device"]~=nil)
cmd(sdkroot.."/sdk-device/main/cmd/switch","OFF");drain(sdkdev);assert(#injected==1)
scheduled();assert(sdkstate.devices["sdk-device"]==nil)
pump(15)
print("official SDK adapter simulation passed")

-- A gang represented as an Edge child owns its own main switch and MQTT identity.
local gang=device("gang-two",false,{main=component("main",{"switch"})})
gang.parent_assigned_child_key="02"
gang.get_model=nil
gang.get_manufacturer=nil
gang:emit_event(event("switch","switch","off"))
sdklist={sdkdev,gang}
local childstate=bridge.attach(sdk,"st-zigbee-switch")
scheduled();pump(8);drain(gang);drain(sdkdev);pump(8)
assert(childstate.devices[gang.id])
local discovery="homeassistant/switch/std_st-direct_home_st-zigbee-switch_gang-two_main_switch/config"
assert(count(discovery)>0)
local gangbase="st-direct/home/st-zigbee-switch/gang-two/main"
assert(count(gangbase.."/state/switch","OFF")>0)
cmd(gangbase.."/cmd/switch","ON");drain(gang);pump(8)
assert(injected[#injected].id==gang.id and injected[#injected].command=="on")
gang.preferences.stMqttExport=false
scheduled();drain(gang);pump(8)
assert(count(discovery,"")>0)
print("switch child discovery and command routing passed")

-- Match the SDK's read-only device and main emitter that returns no event.
local presence=device("hall-presence",false,{main=component("main",{"presenceSensor"})})
local overrides={}
function presence:extend_device(name,fn) overrides[name]=fn end
local proxy=setmetatable({},{
 __index=function(_,key)return overrides[key] or presence[key] end,
 __newindex=function()error("read-only device")end
})
function presence:emit_event(e) self:emit_component_event(self.profile.components.main,e) end
-- Store updates go to the SDK's writable cache; the device itself stays read-only.
function presence:emit_component_event(comp,e)
 e.component_id=comp.id
 self.states[comp.id.."/"..e.capability_id.."/"..e.attribute_id]=e.state
 return e
end
sdklist={sdkdev,proxy}
scheduled();drain(proxy);pump(8)
local pt="st-direct/home/st-zigbee-switch/hall-presence/main/state/presence"
local start=now
proxy:emit_event(event("presenceSensor","presence","present"))
pump(8)
assert(now-start<30 and count(pt,"ON")==1,"presence must be published before snapshot")
proxy:emit_event(event("presenceSensor","presence","not present"))
pump(8)
assert(count(pt,"OFF")==1,"clear must be published without a snapshot")
print("read-only SDK immediate presence events passed")

-- TS011F read requests must not depend on MQTT, relay state, or cached wattage.
local reads={}
package.preload["st.zigbee.zcl.clusters"]=function()
 return {ElectricalMeasurement={ID=0x0B04,attributes={ActivePower={read=function(_,d)return {id=d.id,attribute=0x050B}end}}}}
end
local function plug(id,mfr,cap)
 local d=device(id,false,{main=component("main",cap or {"switch","powerMeter"})})
 function d:get_manufacturer()return mfr end
 function d:get_model()return "TS011F" end
 function d:supports_server_cluster(id)return id==0x0B04 end
 function d:send_to_component(c,msg)
  assert(c=="main" and msg.attribute==0x050B and msg.id==self.id)
  reads[#reads+1]=self.id
 end
 d:emit_event(event("switch","switch","on"))
 d:emit_event(event("powerMeter","power",973,"W"))
 return d
end
local target=plug("poll-plug","_TZ3000_5f43h46b")
local other=plug("other-plug","_TZ3000_other")
local nocap=plug("no-power","_TZ3000_5f43h46b",{"switch"})
sdklist={target,other,nocap,sdkdev}
local pollstate=bridge.attach(sdk,"st-zigbee-switch")
assert(power_tick)
scheduled();power_tick();power_tick()
drain(target);drain(other);drain(nocap);drain(sdkdev)
assert(#reads==1 and reads[1]==target.id,"initial read coalesced; unrelated plugs excluded")
power_tick();drain(target)
assert(#reads==2,"periodic physical read")
target:emit_event(event("powerMeter","power",0,"W"))
target:emit_event(event("switch","switch","off"))
power_tick();drain(target)
assert(#reads==3,"polling continues with relay off")
power_tick()
sdklist={other,nocap,sdkdev};scheduled();drain(target)
assert(#reads==3,"queued read cancelled on missing device")
power_tick();scheduled();power_tick();drain(target)
assert(#reads==3 and not pollstate.devices[target.id],"removed device not polled")
print("TS011F targeted physical polling simulation passed")
-- Explicit power-on preference, no direct relay command or repeat writes.
local writes={}
package.preload["st.zigbee.data_types"]=function()
 return {ClusterId=function(v)return v end,AttributeId=function(v)return v end,Enum8=function(v)return {value=v,ID=0x30} end}
end
package.preload["st.zigbee.cluster_base"]=function()
 return {write_attribute=function(d,c,a,v)
  assert(c==0x0006 and a==0x8002 and v.ID==0x30)
  return {id=d.id,attribute=a,value=v.value}
 end}
end
local function restore_plug(id,mfr)
 local d=plug(id,mfr)
 function d:supports_server_cluster(id)return id==0x0006 or id==0x0B04 end
 function d:send_to_component(c,msg)
  assert(c=="main" and msg.id==self.id)
  if msg.attribute==0x8002 then writes[#writes+1]={id=self.id,value=msg.value}
  else assert(msg.attribute==0x050B) end
 end
 return d
end
local rp=restore_plug("restore-plug","_TZ3000_5f43h46b")
local unrelated=restore_plug("unrelated","_TZ3000_other")
rp.preferences.stPowerRestore="unchanged";unrelated.preferences.stPowerRestore="on"
sdklist={rp,unrelated};local rs=bridge.attach(sdk,"st-zigbee-switch")
scheduled();drain(rp);drain(unrelated);assert(#writes==0)
rp.preferences.stPowerRestore="on";scheduled();scheduled();drain(rp);assert(#writes==1 and writes[1].value==1)
scheduled();drain(rp);assert(#writes==1)
rs=bridge.attach(sdk,"st-zigbee-switch");scheduled();drain(rp);assert(#writes==1,"restart does not resend")
rp.preferences.stPowerRestore="restore";scheduled();drain(rp);assert(#writes==2 and writes[2].value==2)
rp.preferences.stPowerRestore="off";scheduled();rp.preferences.stPowerRestore="unchanged";scheduled();drain(rp);assert(#writes==2,"stale queued write rejected")
rp.preferences.stPowerRestore="off";scheduled();drain(rp);assert(#writes==3 and writes[3].value==0)
rp.preferences.stPowerRestore="on";scheduled();sdklist={unrelated};scheduled();drain(rp);assert(#writes==3,"missing device write rejected")
print("TS011F power restore preference simulation passed")

-- Exact HOBEIAN profiles: report actual data only, never manufacture a distance.
local laundry=device("radar-laundry",true,{main=component("main",{"presenceSensor","battery"})})
local hall=device("radar-hall",false,{main=component("main",{"presenceSensor","battery"})})
local other=device("radar-other",false,{main=component("main",{"presenceSensor"})})
function laundry:get_model()return "TS0601" end
function hall:get_model()return "TS0601" end
function other:get_model()return "TS0601" end
function laundry:get_manufacturer()return "_TZE200_rhgsbacq" end
function hall:get_manufacturer()return "_TZE200_y8jijhba" end
function other:get_manufacturer()return "_TZE200_other" end
local original_reports=0
local radar_template={capability_handlers={},zigbee_handlers={cluster={[0xEF00]={[5]=function() original_reports=original_reports+1;return "original" end}}}}
local radar_state=bridge.wrap(radar_template,"ef00-presence-general-2")
for _,d in ipairs({laundry,hall,other}) do radar_template.lifecycle_handlers.init(drv,d) end
local function radar_flush()
 pump(8)
 for _,d in ipairs({laundry,hall,other})do drain(d) end
 pump(12)
end
radar_flush()
assert(radar_state.session.ready)
local function radar_topic(id)
 return "st-direct/home/ef00-presence-general-2/"..id.."/main/state/radar_dp"
end
local function radar_discovery(id)
 return "homeassistant/sensor/std_st-direct_home_ef00-presence-general-2_"..id.."_main_radar_dp/config"
end
assert(count(radar_discovery("radar-laundry"))>0)
assert(count(radar_discovery("radar-hall"))>0)
assert(count(radar_discovery("radar-other"))==0)
assert(count(radar_topic("radar-laundry"),"No report received")>0)
local function report(d,raw)
 return radar_template.zigbee_handlers.cluster[0xEF00][5](drv,d,{body={zcl_header={cmd={value=5}},zcl_body={body_bytes=raw}}})
end
local raw=string.char(0,1,1,1,0,1,1,101,2,0,4,0,0,0,55)
assert(report(laundry,raw)=="original")
assert(report(hall,raw)=="original")
assert(report(other,raw)=="original")
radar_flush()
assert(count(radar_topic("radar-laundry"),"DP1/type1=01; DP101/type2=00000037")>0)
assert(count(radar_topic("radar-hall"),"DP1/type1=01; DP101/type2=00000037 (unknown)")>0)
assert(count(radar_topic("radar-other"))==0)
local before_bad=count(radar_topic("radar-hall"))
assert(report(hall,string.char(0,1,9,2,0,4,1))=="original")
radar_flush()
assert(count(radar_topic("radar-hall"))==before_bad and original_reports==4)
print("HOBEIAN raw DP diagnostic and original handler preservation passed")

-- Explicit user-triggered read-only query; never poll, never replay retained commands.
local queries={}
package.preload["protocol.tuya"]=function()
 return {send_state_request=function(d,cmd)
  queries[#queries+1]={id=d.id,cmd=cmd};return true
 end}
end
local function query_topic(id)
 return "st-direct/home/ef00-presence-general-2/"..id.."/main/cmd/radar_query"
end
local function query_discovery(id)
 return "homeassistant/button/std_st-direct_home_ef00-presence-general-2_"..id.."_main_radar_query/config"
end
assert(count(query_discovery(laundry.id))>0)
assert(count(query_discovery(hall.id))>0)
assert(count(query_discovery(other.id))==0)
assert(#queries==0)
-- Send directly on the radar session rather than whichever mock socket was created last.
local radar_sock=connections[#connections]
local function press(id,payload,retained)
 push(radar_sock,wire.frame(retained and 0x31 or 0x30,wire.str(query_topic(id))..payload))
 radar_flush()
end
press(hall.id,"PRESS",true);assert(#queries==0)
press(hall.id,"INVALID");assert(#queries==0)
press(other.id,"PRESS");assert(#queries==0)
press(hall.id,"PRESS");assert(#queries==1 and queries[1].id==hall.id and queries[1].cmd==3)
press(hall.id,"PRESS");assert(#queries==1)
press(laundry.id,"PRESS");assert(#queries==2 and queries[2].id==laundry.id)
local attrs_topic=radar_topic(hall.id).."_attributes"
local function latest_attrs()
 for i=#sent,1,-1 do if sent[i].topic==attrs_topic then return sent[i].payload end end
 return ""
end
assert(latest_attrs():find("sent; response not guaranteed",1,true))
assert(report(hall,string.char(0,1,77,2,0,4,0,0,0,42))=="original")
radar_flush()
local attrs=latest_attrs()
assert(attrs:find("DP77",1,true) and attrs:find("0000002A",1,true) and attrs:find("DP101",1,true))
assert(attrs:find("last_report_at",1,true) and attrs:find("last_query_at",1,true))
print("Manual radar query, cooldown, and cumulative diagnostics passed")


-- Regression: reconnect with eight switches must not burst all initial offline frames
-- before giving the socket a chance to drain. Model a constrained socket, not the real hub.
now,workers,devices,sent,connections=0,{},{},{},{}
local orig_tcp=socket.tcp
local startup_failures=0
socket.tcp=function()
 local sock=orig_tcp()
 local send,receive=sock.send,sock.receive
 local offline_burst=0
 function sock:receive(n) offline_burst=0;return receive(self,n) end
 function sock:send(data)
  local h,b=wire.pop(data)
  if h and math.floor(h/16)==3 then
   local t,v=wire.decode_publish(h,b)
   if v=="offline" and (t:sub(-10)=="/available" or t:sub(-13)=="/availability") then
    offline_burst=offline_burst+1
    if offline_burst>6 then startup_failures=startup_failures+1;return nil,"timeout" end
   end
  end
  return send(self,data)
 end
 return sock
end
local many={}
for i=1,8 do
 local d=device("burst-"..i,i==1,{main=component("main",{"switch"})})
 d:emit_event(event("switch","switch","off"));many[i]=d
end
sdklist=many
local burst_state=bridge.attach(sdk,"st-zigbee-switch")
scheduled()
for i=1,60 do pump(1);for _,d in ipairs(many)do drain(d)end end
local burst_root="st-direct/home/st-zigbee-switch"
assert(startup_failures==0 and #connections==1 and count(burst_root.."/availability","online")>0)
for _,d in ipairs(many) do assert(count(burst_root.."/"..d.id.."/available","online")>0) end
connections[#connections].closed=true
for i=1,120 do pump(1);for _,d in ipairs(many)do drain(d)end end
assert(#connections>=2 and startup_failures==0 and count(burst_root.."/availability","online")>=2)
socket.tcp=orig_tcp
print("paced eight-switch startup and reconnect passed")

-- Regression: a fatal socket factory failure must not leave unchanged
-- SDK configuration permanently disconnected.
now,workers,devices,sent,connections=0,{},{},{},{}
local once=true
socket.tcp=function()
 if once then once=false;error("simulated factory failure") end
 return orig_tcp()
end
sdklist={many[1]}
local recovered=bridge.attach(sdk,"st-test-recover")
scheduled();pump(2)
assert(recovered.worker==nil and recovered.session==nil)
scheduled()
for i=1,30 do pump(1);drain(many[1]) end
assert(recovered.session and recovered.session.ready and count("st-direct/home/st-test-recover/availability","online")>0)
socket.tcp=orig_tcp
print("SDK worker restart with unchanged configuration passed")

-- Regression: retry only the confirmed unsent suffix after a partial send.
local tr=require "st_mqtt.transport"
local seen={}
local partial_sock={send=function(_,data)
 seen[#seen+1]=data
 if #seen==1 then return nil,"timeout",2 end
 return #data
end}
tr.send(partial_sock,"abcdef")
assert(#seen==2 and seen[1]=="abcdef" and seen[2]=="cdef")
local stalled={send=function()return nil,"timeout",0 end}
assert(not pcall(tr.send,stalled,"abc"))
print("bounded partial TCP writes passed")


-- Independent watchdog on a wonjj-style lifecycle adapter, not only SDK inventory.
now,workers,devices,sent,connections=0,{},{},{},{}
local tick
local wd={call_on_schedule=function(_,interval,cb,name)
 assert(interval==5 and name=="st-direct-watchdog");assert(tick==nil);tick=cb
end}
local wddev=device("watch-dev",true,{main=component("main",{"switch","button"})})
wddev:emit_event(event("switch","switch","off"))
local wt={capability_handlers={switch={on=command,off=command}}}
local ws=bridge.wrap(wt,"zcl-controls")
local fail_once=true
socket.tcp=function()
 if fail_once then fail_once=false;error("fatal factory error") end
 return orig_tcp()
end
wt.lifecycle_handlers.init(wd,wddev);pump(2)
assert(tick and ws.worker==nil)
tick()
for i=1,24 do pump(1);drain(wddev) end
assert(ws.session and ws.session.ready and #connections==1)
local old_worker=ws.worker;local old_sock=connections[1]
now=now+45;tick()
assert(old_worker.cancel and not old_worker.ready and old_sock.closed)
pump(6);assert(ws.worker==nil)
tick()
for i=1,24 do pump(1);drain(wddev) end
assert(ws.worker~=old_worker and ws.session.ready and #connections==2)
socket.tcp=orig_tcp
print("wonjj watchdog worker restart and stalled-socket cancellation passed")

-- FIFO/coalescing queue with bounded per-cycle traffic, fresh button priority.
local wb="st-direct/home/zcl-controls/watch-dev/main/state/button"
local base_events=count(wb)
wddev:emit_event(event("button","button","pushed"))
now=now+6;pump(8)
assert(count(wb)==base_events,"stale event must not be replayed")
-- Inject a controlled backlog with the same pending-entry shape as put().
local c=ws.session
for i=1,20 do c.sequence=c.sequence+1;c.pending["test/backlog/"..i]={value="x",retain=true,seq=c.sequence} end
wddev:emit_event(event("button","button","pushed"))
local initial=#sent
pump(1)
-- One pump may yield before or after send; give the worker another iteration.
pump(2)
assert(count(wb)==base_events+1,"fresh button must not starve behind state backlog")
for i=1,30 do pump(1) end
local seq={}
for i=initial+1,#sent do
 local n=sent[i].topic:match("^test/backlog/(%d+)$")
 if n then seq[#seq+1]=tonumber(n) end
end
assert(#seq==20,"all pending topics eventually sent")
for i,n in ipairs(seq) do assert(i==n,"oldest topic first") end
print("fair queue and stale/fresh event regression passed")

-- A failing device cache read must not take down other devices; recovery is local.
now,workers,devices,sent,connections=0,{},{},{},{}
local good=device("healthy-device",true,{main=component("main",{"switch"})})
local bad=device("bad-device",false,{main=component("main",{"switch","powerMeter"})})
good:emit_event(event("switch","switch","on"))
bad:emit_event(event("switch","switch","off"));bad:emit_event(event("powerMeter","power",7,"W"))
local getter=bad.get_latest_state
function bad:get_latest_state(comp,cap,attr)
 if cap=="powerMeter" then error("bad cache field") end
 return getter(self,comp,cap,attr)
end
local it={capability_handlers={switch={on=command,off=command}}}
local iso=bridge.wrap(it,"zcl-plugs")
it.lifecycle_handlers.init(drv,good);it.lifecycle_handlers.init(drv,bad)
for i=1,40 do pump(1);drain(good);drain(bad) end
local ir="st-direct/home/zcl-plugs"
assert(iso.session.ready and #connections==1)
assert(count(ir.."/healthy-device/available","online")>0)
assert(count(ir.."/bad-device/available","online")==0)
assert(count(ir.."/bad-device/main/state/switch","OFF")>0,"other field still transmitted")
bad.get_latest_state=getter
it.lifecycle_handlers.infoChanged(drv,bad)
for i=1,30 do pump(1);drain(good);drain(bad) end
assert(count(ir.."/bad-device/available","online")>0 and count(ir.."/bad-device/main/state/power","7")>0)
assert(#connections==1,"device recovery must not reconnect family")
print("per-device cache error isolation and recovery passed")
