# DNS, TLS and email

**Use when:** adding or changing a DNS record, checking certificate
renewal, or investigating undelivered email.

**Needs:** AWS CLI, `jq`, `dig`. Reading is safe. Record changes **change
production**, take effect within minutes, and need the owner's approval.
A wrong apex or name-server change takes the whole site offline.

All Lightsail DNS, certificate and distribution calls must use
`--region us-east-1`.

## Read the zone

```bash
R="--region us-east-1"
aws lightsail get-domain --domain-name linksort.com $R --output json |
  jq -r '.domain.domainEntries[] | [.type, .name, (.target | .[0:60])] | @tsv' | sort
```

What should be there:

| Records | Purpose | If removed |
| --- | --- | --- |
| `A` alias for `linksort.com` and `www.linksort.com` to the distribution | The site | Site unreachable |
| `NS`, `SOA` | Zone itself | Do not edit |
| Two `CNAME` records named `_<hash>` and `_<hash>.www` | Certificate validation | Certificate stops renewing |
| Apex `MX`, SPF `TXT`, `zmail._domainkey` `TXT`, a verification `TXT` | Zoho mailboxes | Inbound mail and mailbox sending fail |
| `mg` `MX`, SPF `TXT`, `krs._domainkey.mg` `TXT`, `_dmarc.mg` `TXT`, `email.mg` `CNAME` | Mailgun, used for password resets | Reset emails land in spam or bounce |

Two `skiff*._domainkey` `CNAME` records are left over from an earlier mail
provider and serve no purpose.

Check delegation and resolution from outside AWS:

```bash
dig +short NS linksort.com
dig +short A linksort.com; dig +short A www.linksort.com
dig +short MX linksort.com; dig +short TXT linksort.com
```

The name servers must match the zone's `NS` record. The registrar is
Namecheap; the registration and the name-server delegation are changed
there, not in AWS, and only by the owner.

## Change a record

**Changes production.** Read the current entry first and keep its exact
values, including its `id`, so the change can be reversed:

```bash
R="--region us-east-1"
aws lightsail get-domain --domain-name linksort.com $R --output json |
  jq -c '.domain.domainEntries[] | select(.name == "example.linksort.com")'
```

These are three separate operations, not a script:

```bash
# Add a new record
aws lightsail create-domain-entry $R --domain-name linksort.com \
  --domain-entry 'name=example.linksort.com,type=TXT,target="\"value\""' \
  --query 'operation.status' --output text

# Change the target of an existing record, keeping its id, name and type
aws lightsail update-domain-entry $R --domain-name linksort.com \
  --domain-entry 'id=<id>,name=example.linksort.com,type=TXT,target="\"new value\""' \
  --query 'operation.status' --output text

# Remove a record (name, type and target must match the existing entry)
aws lightsail delete-domain-entry $R --domain-name linksort.com \
  --domain-entry 'name=example.linksort.com,type=TXT,target="\"value\""' \
  --query 'operation.status' --output text
```

Change a record's target with `update-domain-entry`; do not add a second
`CNAME` or alias beside the old one. For the apex and `www` alias records,
keep `isAlias=true` and never delete before a replacement resolves.

Verify with `dig +short <type> <name> @<one of the zone's name servers>`,
then again through a public resolver after a few minutes.

## Certificate

```bash
aws lightsail get-certificates --region us-east-1 --include-certificate-details --output json |
  jq -c '.certificates[].certificateDetail | {domainName, subjectAlternativeNames, status,
    notAfter, inUse: .inUseResourceCount, renewal: .renewalSummary.renewalStatus}'

# What browsers actually receive
echo | openssl s_client -connect linksort.com:443 -servername linksort.com 2>/dev/null |
  openssl x509 -noout -dates -ext subjectAltName
```

Run the second command from a network without a TLS-inspecting proxy, or it
shows the proxy's certificate. The certificate `linksort-com` covers the
apex and `www`, is attached to the distribution `ls-cdn`, and renews by
itself as long as the two validation `CNAME` records exist. Act if
`notAfter` is under 30 days away, the status is not `ISSUED`, or the renewal
status is not `SUCCESS`: check the validation records first.

Adding a host name (for example `api.linksort.com`) means a new certificate
with all names, validation records for it, attaching it to the distribution
and adding the DNS alias, in that order. Plan it with the owner.

## Distribution

```bash
aws lightsail get-distributions --region us-east-1 --output json |
  jq -c '.distributions[] | {name, status, isEnabled, alternativeDomainNames,
    certificateName, origin: .origin.name, default: .defaultCacheBehavior.behavior,
    cached: [.cacheBehaviors[].path]}'
```

Clear the edge cache after replacing a static file that kept its name.
**Changes production**, harmless but briefly raises origin load:

```bash
aws lightsail reset-distribution-cache --region us-east-1 --distribution-name ls-cdn \
  --query 'status' --output text
```

## Email not arriving

The only email the app sends is the password reset, from
`noreply@linksort.com` through Mailgun's `mg.linksort.com` domain.

1. Confirm the request reached the server: look for the reset request in
   the application logs around the reported time, without copying
   addresses.
2. Check Sentry for a Mailgun error at that time.
3. Check the `mg` records above with `dig`.
4. The delivery outcome itself is in the Mailgun dashboard, which only the
   owner can open.
