-- Verify the wait contract for each shipped MQTT transport without a hub.
local paths={"direct/lua/transport.lua","edge/st-local-manager/src/transport.lua","edge/st-local-edge/src/transport.lua"}
for _,path in ipairs(paths) do
 local M=assert(loadfile(path))()
 local rx,tx,tcp={},{},{}
 local sent,drained,reads,sleeps,closed=0,0,0,0,0
 local function close() closed=closed+1 end
 rx.close=close;tx.close=close
 function rx:setsockname(ip,p) assert(ip=="127.0.0.1" and p==0);return 1 end
 function rx:getsockname() return "127.0.0.1",34567 end
 function tx:setpeername(ip,p) assert(ip=="127.0.0.1" and p==34567);return 1 end
 function rx:settimeout(t) assert(t==0) end
 tx.settimeout=rx.settimeout
 function tx:send(b) assert(b=="w");sent=sent+1;return 1 end
 function rx:receive() drained=drained+1;return "w" end
 function tcp:receive(n) assert(n==1);reads=reads+1;return "x" end
 local created,mode=0,"wake"
 local w
 local sock={udp=function()created=created+1;return created==1 and rx or tx end,sleep=function()sleeps=sleeps+1 end}
 function sock.select(r,_,timeout)
  assert(r[1]==tcp and r[2]==rx)
  if mode=="wake" then
   assert(timeout==0.2)
   -- Arrives while the MQTT reader is idle, not after timeout.
   M.signal(w);M.signal(w)
   return {rx},{}
  elseif mode=="both" then assert(timeout==0.001);return {tcp,rx},{}
  elseif mode=="idle" then assert(timeout==0.2);return {},{},"timeout"
  else error("select unavailable") end
 end
 w=assert(M.open_wake(sock))
 assert(M.wait(sock,tcp,w,0.2,false)=="" and sent==1 and drained==1 and reads==0 and not w.queued)
 mode="both";M.signal(w)
 assert(M.wait(sock,tcp,w,0.2,true)=="x" and sent==2 and drained==2 and reads==1)
 mode="idle"
 assert(M.wait(sock,tcp,w,0.2,false)=="" and reads==1 and sleeps==0)
 mode="failed"
 assert(M.wait(sock,tcp,w,0.2,false)=="x" and w.closed and closed==2)
 M.close_wake(w);M.signal(w)
 assert(closed==2 and sent==2)
 assert(M.open_wake({})==nil)
end
print("PASS: all MQTT transports wake on queued outbound and still service inbound")
