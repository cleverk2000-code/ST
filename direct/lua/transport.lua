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
return M
