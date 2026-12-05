.pragma library
// Readable router labels for the path diagram. A long reverse name
// is shown as two short lines, who and where first and which device
// second, instead of a middle-elided hostname that keeps the
// repetitive suffix and drops the location and device. The full name
// stays in the hop table and the node tooltip.

// Registrable domain → operator. Display names only; nothing here
// infers geography.
var OPERATORS = {
  "cogentco.com": "Cogent",
  "he.net": "HE",
  "level3.net": "Lumen",
  "lumen.tech": "Lumen",
  "zayo.com": "Zayo",
  "telia.net": "Arelion",
  "arelion.net": "Arelion",
  "ntt.net": "NTT",
  "gtt.net": "GTT",
  "1e100.net": "Google",
  "amazonaws.com": "AWS",
  "cloudflare.com": "Cloudflare",
  "comcast.net": "Comcast",
  "charter.com": "Charter",
  "spectrum.com": "Spectrum",
  "att.net": "AT&T",
  "verizon.net": "Verizon",
  "alter.net": "Verizon"
}

// Operators that name routers <interface>.<router>.<site>.… — the
// site label is the useful "where", the router and port the "which".
var SITE_STYLE = { "cogentco.com": true, "he.net": true }

// Second-level labels under a two-letter ccTLD that are not
// registrable on their own (example.co.uk, example.com.au).
var CC_SLD = { co: 1, com: 1, net: 1, org: 1, ne: 1, or: 1, ac: 1,
               gov: 1, edu: 1 }

// Labels that only restate an address ("2001-db8-0-1-0-…",
// "192-0-2-1", "c-192-0-2-1") or say nothing about the device:
// the address is already on the node's address line.
var GENERIC = { ipv6: 1, ipv4: 1, v6: 1, v4: 1, static: 1, dynamic: 1,
                dsl: 1, cust: 1, customer: 1, host: 1, ip: 1 }
function encodesAddress(label) {
  var parts = label.split("-")
  var hexy = 0, num = 0
  for (var i = 0; i < parts.length; i++) {
    if (/^[0-9]{1,3}$/.test(parts[i])) num++
    if (/^[0-9a-f]{1,4}$/.test(parts[i])) hexy++
  }
  return num >= 4 || (hexy >= 4 && hexy >= parts.length - 1)
}
function meaningful(labels) {
  var out = []
  for (var i = 0; i < labels.length; i++)
    if (!GENERIC[labels[i]] && !encodesAddress(labels[i])) out.push(labels[i])
  return out
}

function isAddress(s) {
  return /^[0-9.]+$/.test(s) || s.indexOf(":") >= 0
}

function registrable(labels) {
  var n = labels.length
  if (n >= 3 && labels[n - 1].length === 2 && CC_SLD[labels[n - 2]])
    return 3
  return Math.min(2, n)
}

// → { primary, secondary }. secondary may be "" (one-line label);
// callers reserve its line either way so nodes stay aligned.
function router(name) {
  if (!name) return { primary: "", secondary: "" }
  var full = String(name).replace(/\.$/, "")
  if (isAddress(full) || full.indexOf(".") < 0)
    return { primary: full, secondary: "" }
  var labels = full.toLowerCase().split(".")
  var k = registrable(labels)
  var domain = labels.slice(labels.length - k).join(".")
  var rawRest = labels.slice(0, labels.length - k)
  var rest = meaningful(rawRest)
  var op = OPERATORS[domain]

  if (domain === "amazonaws.com" && /^ec2-/.test(rawRest[0] || ""))
    // ec2-192-0-2-10.compute-1… — the encoded IP is already on
    // the node's address line.
    return { primary: "AWS EC2", secondary: "" }

  if (SITE_STYLE[domain] && rest.length >= 3)
    return { primary: op + " " + rest[2],
             secondary: rest[1] + " · " + rest[0] }

  if (op)
    return { primary: op, secondary: rest.length ? rest[0] : "" }

  // Unknown operator: the device's own label first, its domain under.
  if (rest.length === 0)
    return rawRest.length ? { primary: domain, secondary: "" }
      : { primary: full, secondary: "" }
  // The device's own label keeps its original case.
  return { primary: rest[0] === rawRest[0] ? full.split(".")[0] : rest[0],
           secondary: domain }
}
