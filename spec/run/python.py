"""Checks drop-in/prayer_times.py against spec/cases.json. Usage: python3 spec/run/python.py"""
import json, re, sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'drop-in'))
from prayer_times import day_parts, night_parts, prayer_at, prayer_times, qibla

cases = json.loads((root / 'spec/cases.json').read_text('utf8'))
snake = lambda s: re.sub(r'[A-Z]', lambda m: '_' + m[0].lower(), s)


def options(o):
    out = {snake(k): v for k, v in o.items()}
    if isinstance(out.get('method'), dict):
        out['method'] = {snake(k): v for k, v in out['method'].items()}
    return out


failures = []
for o, expected in cases['times']:
    t = prayer_times(**options(o))
    midnight = datetime.fromisoformat(t.date).replace(tzinfo=timezone.utc)
    for name, minutes in expected.items():
        at = getattr(t, snake(name))
        got = None if at is None else (at - midnight) / timedelta(minutes=1)
        if (got is None) != (minutes is None) or (got is not None and abs(got - minutes) > 1e-4):
            failures.append(f'{o} {name}: expected {minutes}, got {got}')
for o, instant, current, following, at in cases['now']:
    parse = lambda s: datetime.fromisoformat(s.replace('Z', '+00:00'))
    n = prayer_at(parse(instant), **options(o))
    if (n.current, n.next, n.next_at) != (current, following, at and parse(at)):
        failures.append(f'{o} at {instant}: expected {current}, {following}, {at}, got {n}')
for kind, parts_of, names in (
        ('night', night_parts, ('first_third', 'midnight', 'last_third', 'last_sixth')),
        ('day', day_parts, ('quarter', 'middle'))):
    for o, *expected in cases[kind]:
        parts = parts_of(**options(o))
        midnight = datetime.fromisoformat(o['date']).replace(tzinfo=timezone.utc)
        got = [at and (at - midnight) / timedelta(minutes=1) for at in (getattr(parts, name) for name in names)]
        if got != expected:
            failures.append(f'{kind} {o}: expected {expected}, got {got}')
for lat, lng, degrees in cases['qibla']:
    if abs(qibla(lat, lng) - degrees) > 1e-5:
        failures.append(f'qibla {lat} {lng}: expected {degrees}, got {qibla(lat, lng)}')
for bad in cases['invalid']:
    try:
        prayer_times(**options({**cases['valid'], **bad}))
        failures.append(f'accepted {bad}')
    except ValueError:
        pass
print('\n'.join(failures[:20]))
total = sum(len(cases[k]) for k in ('times', 'now', 'night', 'day', 'qibla', 'invalid'))
print(f'python: {total} cases, {len(failures)} failures')
sys.exit(bool(failures))
