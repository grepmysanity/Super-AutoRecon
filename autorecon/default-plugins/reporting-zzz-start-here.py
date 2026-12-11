#!/usr/bin/env python3
# Local addition 2026-12-10. A finished scan leaves ~56 entries in one flat directory, sorted
# alphabetically, which puts _all_emails.txt first and _triage.md near the end. Under exam time
# pressure that is the wrong first impression: nothing in the listing says where to start.
# This writes 00-START-HERE.md, which sorts first, naming the reading order and grouping every
# other entry by what it is for. It reads saved output only and never contacts a target.

import os
import re

from autorecon.config import config
from autorecon.plugins import Report

# (heading, why it matters, [filenames]) in the order an operator should actually read them.
ORDER = [
	('1. Triage — start here', 'open services, product versions and the leads drawn from them',
	 ['_triage.md']),
	('2. Manual commands', 'what AutoRecon deliberately did not run: review, then run what you choose',
	 ['_manual_commands.txt']),
	('3. Engagement overview', 'every target in one table; names and observations seen across hosts',
	 ['_overview.md']),
	('4. Service check ledger', 'per service: what was checked, what the artifact proves, what is indeterminate',
	 ['_service_check_ledger.md']),
	('5. Coverage', 'ports with little or no enumeration, and failed scan outputs worth re-running',
	 ['_coverage.md']),
]

GROUPS = [
	('Raw scan output', ['_full_tcp_nmap.txt', '_quick_tcp_nmap.txt', '_custom_ports_tcp_nmap.txt',
	                     '_top_100_udp_nmap.txt', '_custom_ports_udp_nmap.txt']),
	('Harvested names', ['_all_users.txt', '_all_hostnames.txt', '_all_emails.txt', '_names.md',
	                     '_harvest_usernames.txt', '_harvest_hostnames.txt', '_harvest_emails.txt',
	                     '_harvest_link_hosts.txt']),
	('Evidence quality', ['_evidence_consistency.md', '_host_identity_evidence.md',
	                      '_import_preflight.md', '_run_comparison.md']),
	('Reporting', ['_sysreptor.md', '_sysreptor_overview.md', '_tools_used.md',
	               '_searchsploit_versions.txt']),
	('Your own files', ['notes.txt', 'local.txt', 'proof.txt']),
	('Provenance', ['_commands.log', '_autorecon_invocations.txt', '_run_manifest.json',
	                '_patterns.log', '_rerun_with_domain.sh']),
]


def _svc_table(scandir):
	"""Port -> service, lifted from _triage.md so this page needs no second source of truth."""
	rows = []
	try:
		with open(os.path.join(scandir, '_triage.md'), errors='replace') as fh:
			inside = False
			for line in fh:
				if line.startswith('## Open services'):
					inside = True
					continue
				if inside:
					if line.startswith('##'):
						break
					m = re.match(r'\|\s*(\d+)/(tcp|udp)\s*\|\s*([^|]*)\|\s*([^|]*)\|', line)
					if m:
						rows.append((int(m.group(1)), m.group(2), m.group(3).strip(), m.group(4).strip()))
	except OSError:
		pass
	return rows


class StartHere(Report):

	def __init__(self):
		super().__init__()
		self.name = 'Start Here Index'
		self.slug = 'start-here'
		self.tags = ['default', 'safe', 'report', 'local-addition']

	async def run(self, targets):
		for t in targets:
			try:
				self._one(t)
			except Exception as e:
				# A reading index is never worth failing a scan over.
				print(f'[!] start-here: {t.address}: {e.__class__.__name__}: {e}')

	def _one(self, t):
		scandir = t.scandir
		if not os.path.isdir(scandir):
			return
		present = set(os.listdir(scandir))
		P = [f'# Start here — {t.address}', '',
		     'Index of this scan directory, in reading order. Generated from saved output; '
		     'it contacts nothing and proves nothing on its own.', '']

		svcs = _svc_table(scandir)
		if svcs:
			P += [f'## Open services ({len(svcs)})', '', '| Port | Service | Product / version | Files |',
			      '|---|---|---|---|']
			for port, proto, name, prod in sorted(svcs):
				d = f'{proto}{port}'
				n = len(os.listdir(os.path.join(scandir, d))) if os.path.isdir(os.path.join(scandir, d)) else 0
				where = f'`{d}/` ({n})' if n else '**none**'
				P.append(f'| {port}/{proto} | {name} | {prod} | {where} |')
			P += ['', 'A service with **none** got no plugin output: enumerate it by hand before ruling it out.', '']

		P += ['## Read in this order', '']
		for head, why, files in ORDER:
			have = [f for f in files if f in present]
			if have:
				P.append(f'- **{head}** — {why}')
				P.append(f'  - ' + ', '.join(f'`{f}`' for f in have))
		P.append('')

		P += ['## Everything else, by purpose', '']
		listed = {f for _, _, fs in ORDER for f in fs}
		for title, files in GROUPS:
			have = [f for f in files if f in present]
			if have:
				P.append(f'- **{title}:** ' + ', '.join(f'`{f}`' for f in have))
				listed.update(have)
		ports = sorted(d for d in present if re.fullmatch(r'(tcp|udp)\d+', d))
		if ports:
			P.append('- **Per-service output:** ' + ', '.join(f'`{d}/`' for d in ports))
			listed.update(ports)
		rest = sorted(f for f in present - listed
		              if not f.endswith('.json') and f not in ('xml', 'report.md', '00-START-HERE.md'))
		if rest:
			P.append('- **Not categorised:** ' + ', '.join(f'`{f}`' for f in rest))
		P += ['', 'Each `.md` above has a `.json` twin for tooling; `xml/` holds the raw nmap XML and '
		      '`report.md/` the per-service note stubs. They are left out here on purpose.', '']

		out = os.path.join(scandir, '00-START-HERE.md')
		tmp = out + '.tmp'
		with open(tmp, 'w', encoding='utf-8') as fh:
			fh.write('\n'.join(P) + '\n')
		os.replace(tmp, out)
