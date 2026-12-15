-- SmartThings cosock-compatible MQTT I/O. Avoid zero-timeout bulk reads.
local M = {}
function M.send(sock, data)
  -- A LuaSocket/cosock send can return a last-byte index on partial progress.
  -- Retry only the confirmed unsent suffix, with a finite no-progress budget.
  local pos, stalls = 1, 0
  while pos <= #data do
    local tail = data:sub(pos)
    local n, err, partial = sock:send(tail)
    if n == true or n == #tail then return end
    if err == "closed" then error("send_closed") end
    local progress = type(n) == "number" and n or partial
    if type(progress) ~= "number" or progress < 0 or progress > #tail or progress % 1 ~= 0 then
      if err == "timeout" then error("send_timeout") end
      error("send_failed")
    end
    if progress > 0 then pos = pos + progress; stalls = 0
    else
      stalls = stalls + 1
      if stalls >= 2 then error(err == "timeout" and "send_timeout" or "short_write") end
    end
    if pos > #data then return end
    if err ~= nil and err ~= "timeout" then error("send_failed") end
  end
end
function M.read(sock)
  local data, err, partial = sock:receive(1)
  if data ~= nil and type(data) ~= "string" then error("invalid_read_type") end
  if type(data) == "string" and #data > 0 then return data end
  if err == "closed" then error("receive_closed") end
  if err ~= nil and err ~= "timeout" then error("receive_failed") end
  if type(partial) == "string" and #partial > 0 then return partial end
  return ""
end
-- A loopback-only datagram wakes select without creating a second MQTT
-- writer. Coalesce wakeups: the state/event queues remain authoritative.
function M.open_wake(socket)
  if type(socket.udp)~="function" or type(socket.select)~="function" then return nil end
  local rx,tx
  local ok=pcall(function()
    rx=assert(socket.udp())
    assert(rx:setsockname("127.0.0.1",0))
    rx:settimeout(0)
    local _,port=rx:getsockname()
    assert(tonumber(port) and tonumber(port)>0)
    tx=assert(socket.udp())
    assert(tx:setpeername("127.0.0.1",port))
    tx:settimeout(0)
  end)
  if ok then return {rx=rx,tx=tx} end
  if tx then pcall(tx.close,tx) end
  if rx then pcall(rx.close,rx) end
end

function M.close_wake(w)
  if not w or w.closed then return end
  w.closed=true
  pcall(w.tx.close,w.tx)
  pcall(w.rx.close,w.rx)
end

function M.signal(w)
  if not w or w.closed or w.queued then return end
  w.queued=true
  local ok,n=pcall(w.tx.send,w.tx,"w")
  if not ok or not n then w.queued=false end
end

function M.wait(socket,sock,w,idle,queued)
  if w and not w.closed then
    -- Even when outbound work remains, check TCP readiness between batches.
    local ok,readable,_,err=pcall(socket.select,{sock,w.rx},{},queued and 0.001 or idle)
    if ok and type(readable)=="table" and (not err or err=="timeout") then
      local tcp_ready=false
      for _,s in ipairs(readable) do
        if s==w.rx then
          w.rx:receive()
          w.queued=false
        elseif s==sock then tcp_ready=true end
      end
      return tcp_ready and M.read(sock) or ""
    end
    -- Some hub runtimes may not support a selectable loopback socket.
    M.close_wake(w)
  end
  local data=M.read(sock)
  if #data==0 then socket.sleep(0.02) end
  return data
end

return M
