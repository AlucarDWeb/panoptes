local tern = require("tern")

return function(request, done)
    local ok, err = pcall(function()
        tern.process.run({ "python3", "-I", tern.plugin.dir .. "/storage.py" }, {
            stdin = tern.json.encode(request),
            timeout_ms = if request.op == "pull-request" then 70000 else 10000,
        }, function(result, cx)
            if result.status ~= 0 then
                done(nil, if result.timed_out then "Storage operation timed out."
                    else "Storage process failed: " .. result.stderr, cx)
                return
            end
            local decoded, reply = pcall(tern.json.decode, result.stdout)
            if not decoded then
                done(nil, "Invalid response from Panoptes storage.", cx)
                return
            end
            done(reply, reply.error, cx)
        end)
    end)
    if not ok then done(nil, tostring(err)) end
end
