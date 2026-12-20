local _, ns = ...

-- SHA-256 in plain Lua 5.1 arithmetic. It doesn't use WoW's `bit` library, so it gives the same result in the
-- client and in the offline tests, and never depends on how a client signs 32-bit results.
local Hash = {}
ns.Hash = Hash

local floor, byte, char = math.floor, string.byte, string.char
local MOD = 4294967296

-- 4-bit lookup tables; 32-bit operations run nibble by nibble.
local XOR4, AND4 = {}, {}
for a = 0, 15 do
    XOR4[a], AND4[a] = {}, {}
    for b = 0, 15 do
        local x, y, xr, ar, bitValue = a, b, 0, 0, 1
        for _ = 1, 4 do
            local xb, yb = x % 2, y % 2
            if xb ~= yb then xr = xr + bitValue end
            if xb == 1 and yb == 1 then ar = ar + bitValue end
            x, y, bitValue = (x - xb) / 2, (y - yb) / 2, bitValue * 2
        end
        XOR4[a][b], AND4[a][b] = xr, ar
    end
end

local function bitop(t, a, b)
    local r, m = 0, 1
    for _ = 1, 8 do
        local x, y = a % 16, b % 16
        r = r + t[x][y] * m
        a, b, m = (a - x) / 16, (b - y) / 16, m * 16
    end
    return r
end

local function bxor(a, b) return bitop(XOR4, a, b) end
local function band(a, b) return bitop(AND4, a, b) end
local function bnot(a) return MOD - 1 - a end

local POW = {}
for i = 0, 32 do POW[i] = 2 ^ i end

local function rshift(a, n) return floor(a / POW[n]) end
local function rrotate(a, n)
    local low = a % POW[n]
    return (a - low) / POW[n] + low * POW[32 - n]
end

local K = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local function pad(msg)
    local len = #msg
    local bits = len * 8
    local extra = 64 - ((len + 9) % 64)
    if extra == 64 then extra = 0 end
    local tail = {}
    for i = 8, 1, -1 do
        local b = bits % 256
        tail[i] = char(b)
        bits = (bits - b) / 256
    end
    return msg .. "\128" .. string.rep("\0", extra) .. table.concat(tail)
end

local function chunk(msg, start, H)
    local w = {}
    for i = 0, 15 do
        local a, b, c, d = byte(msg, start + i * 4, start + i * 4 + 3)
        w[i] = ((a * 256 + b) * 256 + c) * 256 + d
    end
    for i = 16, 63 do
        local v, u = w[i - 15], w[i - 2]
        local s0 = bxor(bxor(rrotate(v, 7), rrotate(v, 18)), rshift(v, 3))
        local s1 = bxor(bxor(rrotate(u, 17), rrotate(u, 19)), rshift(u, 10))
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) % MOD
    end
    local a, b, c, d, e, f, g, h = H[1], H[2], H[3], H[4], H[5], H[6], H[7], H[8]
    for i = 0, 63 do
        local S1 = bxor(bxor(rrotate(e, 6), rrotate(e, 11)), rrotate(e, 25))
        local ch = bxor(band(e, f), band(bnot(e), g))
        local t1 = (h + S1 + ch + K[i + 1] + w[i]) % MOD
        local S0 = bxor(bxor(rrotate(a, 2), rrotate(a, 13)), rrotate(a, 22))
        local maj = bxor(bxor(band(a, b), band(a, c)), band(b, c))
        local t2 = (S0 + maj) % MOD
        h, g, f, e, d, c, b, a = g, f, e, (d + t1) % MOD, c, b, a, (t1 + t2) % MOD
    end
    H[1], H[2], H[3], H[4] = (H[1] + a) % MOD, (H[2] + b) % MOD, (H[3] + c) % MOD, (H[4] + d) % MOD
    H[5], H[6], H[7], H[8] = (H[5] + e) % MOD, (H[6] + f) % MOD, (H[7] + g) % MOD, (H[8] + h) % MOD
end

-- Lowercase hex SHA-256 of a byte string.
function Hash.Sha256(msg)
    msg = pad(tostring(msg))
    local H = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 }
    for start = 1, #msg, 64 do chunk(msg, start, H) end
    local out = {}
    -- Two 16-bit halves: "%x" on values of 2^31 and up depends on the platform's C long in Lua 5.1.
    for i = 1, 8 do out[i] = string.format("%04x%04x", floor(H[i] / 65536), H[i] % 65536) end
    return table.concat(out)
end
