# Copyright (c) 2026 jonrisby.
# Released under the same MIT licence as dbus-systemcalc-py (see LICENSE).
"""Aggregate charge-current allocation across independent VE.Bus systems.

Stock DVCC (systemcalc 2.255 to at least 2.266) sends the same charge-current
remainder to every VE.Bus system when DvccControlAllMultis is enabled. That
is correct for a single system, but when two independent Multis charge the
same battery from separate AC inputs the battery receives up to twice the BMS
charge-current limit (CCL).

This module divides the Multi share of the BMS budget between the systems so
that the sum of the commanded BOL charge currents never exceeds it:

* only systems that can charge (VE.Bus connected and AC input connected, or
  measurably charging) receive a share; the others get zero;
* shares are equal, capped at each unit's configured charger maximum
  (/Dc/0/MaxChargeCurrent), with the unused part of a cap given to the others;
* a unit that persistently charges well below its share donates the unused
  part, keeping a growth reserve, and reclaims it as soon as it needs it;
* reductions are applied immediately; increases are only granted out of
  headroom not still claimed by a recent higher command of another unit
  (decrease-before-increase), so a transfer between units never commands
  more than the budget while the reduction is still taking effect;
* a unit that disappears keeps its last command reserved for longer than the
  documented 5 minute VE.Bus BOL timeout, so its possible continued charging
  is never handed to another unit;
* a newly seen or reappearing unit is assumed to be charging at its highest
  plausible limit until its own (lower) command has settled;
* a unit measured charging above every command in force over the settle
  window (stuck BOL, another writer, gain error) has the excess held out of
  the shared budget, so the others are reduced to compensate.

The class is pure Python with no D-Bus access. Time is supplied by the caller
in seconds. All commands are whole amperes, rounded down.
"""

from collections import deque
from math import floor, ceil, isfinite

VERSION = 1

# Budget margin. The budget given to the Multis is
#     floor(remainder - MARGIN_A - MARGIN_FRACTION * remainder).
# Justification (TEST-REPORT / HISTORICAL-REPLAY): measured unit current
# follows its BOL with gain ~1 and offset ~0 A (+-2.5 A p05-p95) once the
# ~6-7 s end-to-end lag is modelled; the margin covers sensor disagreement
# and the remaining lag on a falling CCL. It is a setting in dvcc.py.
MARGIN_A = 5
MARGIN_FRACTION = 0.0

# A higher command stays "in force" for this long after it was replaced.
# Measured end-to-end response: DVCC phase 0-3 s + ~2 s transport + ~4 s
# first-order lag (63 %). 15 s covers ~3 time constants after delivery.
SETTLE_S = 15

# A unit that vanished keeps its last command reserved this long. VE.Bus BOL
# times out after 5 minutes without refresh (MK2 protocol 3.14 section 6.4).
LOST_RESERVE_S = 330

# A unit with this much positive DC current is treated as charging even if
# its AC input reports disconnected.
ACTIVE_CURRENT_A = 2.0

# Under-use donation.
DONATE_GAP_A = 8.0          # filtered current this far below its command ...
DONATE_AFTER_S = 30         # ... for this long starts a donation
DONATE_RESERVE_A = 5.0      # a donor keeps max(reserve, fraction * demand)
DONATE_RESERVE_FRACTION = 0.15
RECLAIM_GAP_A = 3.0         # current within this of its cap ends it
DONATE_STEP_A = 5.0         # a donor cap is only lowered by more than this
DEMAND_FILTER_S = 5.0       # time constant of the demand estimate

# Over-delivery: measured DC current above the highest command in force over
# the settle window by more than OVERDELIVERY_TOL_A (the measured BOL tracking
# scatter is +-2.5 A p05-p95) for at least OVERDELIVERY_AFTER_S is held out of
# the budget. The window already absorbs the plant lag, so the debounce only
# rejects single noisy samples (two DVCC cycles).
OVERDELIVERY_TOL_A = 3.0
OVERDELIVERY_AFTER_S = 6


def _num(v):
	return isinstance(v, (int, float)) and not isinstance(v, bool) and isfinite(v)


class UnitView(object):
	""" Snapshot of one VE.Bus system as seen on D-Bus. Unknown values are
	    None. """
	__slots__ = ('service', 'connected', 'ac_connected', 'dc_current',
		'bol', 'ram_limit')

	def __init__(self, service, connected=True, ac_connected=None,
			dc_current=None, bol=None, ram_limit=None):
		self.service = service
		self.connected = connected
		self.ac_connected = ac_connected
		self.dc_current = dc_current
		self.bol = bol
		self.ram_limit = ram_limit


class _Unit(object):
	def __init__(self, service):
		self.service = service
		self.history = deque()  # (time, command) of recent commands
		self.last = None        # command currently in force (or assumed)
		self.lost_since = None
		self.reserve = 0
		self.mismatch_since = None
		self.over_since = None
		self.foreign = 0
		self.demand = None      # low-pass filtered positive DC current
		self.under_since = None
		self.lower_since = None
		self.donating = False
		self.donor_cap = 0
		self.target = 0
		self.eligible = False
		self.exposure = 0


class MultiChargeAllocator(object):
	def __init__(self, margin_a=MARGIN_A, margin_fraction=MARGIN_FRACTION,
			settle_s=SETTLE_S, lost_reserve_s=LOST_RESERVE_S):
		self.margin_a = margin_a
		self.margin_fraction = margin_fraction
		self.settle_s = settle_s
		self.lost_reserve_s = lost_reserve_s
		self.reset()

	def reset(self):
		self.units = {}
		self.budget = None
		self.remainder = None
		self.held = 0
		self._last_now = None

	# ------------------------------------------------------------------
	def budget_for(self, remainder):
		""" Whole amperes the Multis may share, or 0 if unknown/invalid. """
		if not _num(remainder) or remainder <= 0:
			return 0
		margin = max(0.0, self.margin_a) + max(0.0, self.margin_fraction) * remainder
		return max(0, int(floor(remainder - margin)))

	def allocate(self, now, remainder, views):
		""" Normal DVCC cycle. remainder is the stock Multi remainder (BMS CCL
		    after solar, DC system and other caps), or None if unknown.
		    views lists every VE.Bus system DVCC controls. Returns
		    {service: amps} for every listed service. """
		self._tick(now)
		budget = self.budget_for(remainder)
		self.remainder = remainder if _num(remainder) else None
		self._presence(now, views, budget)
		bymap = dict((v.service, v) for v in views)
		self.held = self._held(now, bymap)
		self._targets(now, max(0, budget - self.held), views)
		commands = self._commit(now, budget, bymap)
		self.budget = budget
		return commands

	def restrict(self, now, reduction):
		""" Event path for a falling BMS limit between DVCC cycles. Lowers
		    the budget by `reduction` amperes and scales the commands down
		    proportionally if they no longer fit. Never raises a command.
		    Returns {service: amps} for the commands that changed. """
		if self.budget is None or not _num(reduction) or reduction <= 0:
			return {}
		self._tick(now)
		budget = max(0, int(floor(self.budget - reduction)))
		self.budget = budget
		active = [u for u in self.units.values()
			if u.lost_since is None and (u.last or 0) > 0]
		total = sum(u.last for u in active)
		room = max(0, budget - self.held)
		if total <= room:
			return {}
		changed = {}
		for u in active:
			c = int(floor(u.last * room / float(total)))
			if c < u.last:
				self._record(u, now, c)
				changed[u.service] = c
		return changed

	def zero_all(self, now):
		""" Charge-current zero for every known unit, e.g. on BMS loss.
		    Returns {service: 0}. Donation state is cleared. """
		self._tick(now)
		self.budget = 0
		out = {}
		for u in self.units.values():
			u.donating = False
			u.under_since = None
			u.target = 0
			if u.lost_since is None:
				self._record(u, now, 0)
				out[u.service] = 0
		return out

	def status(self):
		units = {}
		for u in self.units.values():
			units[u.service] = {
				'command': u.last, 'target': u.target, 'eligible': u.eligible,
				'donating': u.donating, 'lost': u.lost_since is not None,
				'exposure': u.exposure, 'foreign': u.foreign}
		return {'budget': self.budget, 'remainder': self.remainder,
			'held': self.held, 'units': units}

	# ------------------------------------------------------------------
	def _tick(self, now):
		# A clock that goes backwards would release reservations early;
		# treat it as no time having passed.
		if self._last_now is not None and now < self._last_now:
			now = self._last_now
		self._last_now = now
		return now

	def _record(self, u, now, command):
		u.history.append((now, command))
		u.last = command

	def _assumed_in_force(self, view, u, budget):
		""" Highest limit a newly seen or reappearing unit could be charging
		    at: its reported BOL, its RAM charger limit, or what we last
		    commanded. If none is known, the whole budget. """
		candidates = [x for x in (view.bol, view.ram_limit, u.last)
			if _num(x) and x >= 0]
		return max(candidates) if candidates else budget

	def _presence(self, now, views, budget):
		listed = set()
		for v in views:
			listed.add(v.service)
			u = self.units.get(v.service)
			if u is None:
				u = self.units[v.service] = _Unit(v.service)
				fresh = True
			else:
				fresh = False
			if v.connected:
				if fresh or u.lost_since is not None:
					# New or reappearing: assume the worst until our own
					# command has settled.
					u.lost_since = None
					u.donating = False
					u.under_since = None
					u.demand = None
					self._record(u, now, self._assumed_in_force(v, u, budget))
			elif u.lost_since is None:
				# Reserve everything that may still be in force, including a
				# higher command replaced less than SETTLE_S ago.
				u.reserve = self._exposure(u, v, now)
				u.lost_since = now
		for s, u in list(self.units.items()):
			if s in listed:
				continue
			if u.lost_since is None:
				u.reserve = self._exposure(u, None, now)
				u.lost_since = now
			elif now - u.lost_since > self.lost_reserve_s:
				del self.units[s]

	def _held(self, now, views):
		""" Current that the allocator cannot command away and must keep
		    out of the shared budget: reservations of lost units, and, for
		    longer than the settle time, a BOL reported above our command
		    (another writer, or a command that was never applied) or a
		    measured current above every command in force (stuck BOL, gain
		    error, unknown limiter). """
		held = 0
		for u in self.units.values():
			if u.lost_since is not None:
				u.foreign = 0
				u.mismatch_since = None
				u.over_since = None
				if now - u.lost_since <= self.lost_reserve_s:
					held += u.reserve
				continue
			v = views.get(u.service)
			bol_over = dc_over = 0
			if v is not None and _num(u.last):
				if _num(v.bol) and v.bol > u.last + 0.5:
					bol_over = v.bol - u.last
				if _num(v.dc_current):
					dc_over = max(0, v.dc_current - self._window_max(u, now) - OVERDELIVERY_TOL_A)
			if bol_over > 0:
				if u.mismatch_since is None:
					u.mismatch_since = now
			else:
				u.mismatch_since = None
			if dc_over > 0:
				if u.over_since is None:
					u.over_since = now
			else:
				u.over_since = None
			u.foreign = 0
			if u.mismatch_since is not None and now - u.mismatch_since > self.settle_s:
				u.foreign = bol_over
			if u.over_since is not None and now - u.over_since >= OVERDELIVERY_AFTER_S:
				u.foreign = max(u.foreign, dc_over)
			held += u.foreign
		return held

	def _window_max(self, u, now):
		""" Highest of our commands in force at any time in the settle
		    window. A command is in force from its time until the next one,
		    so the command replaced just before the window started counts. """
		start = now - self.settle_s
		while len(u.history) > 1 and u.history[1][0] <= start:
			u.history.popleft()
		return max([c for t, c in u.history] + [u.last or 0])

	def _exposure(self, u, view, now):
		""" Highest charge current this unit may still be allowed to draw. """
		if u.lost_since is not None:
			return u.reserve if now - u.lost_since <= self.lost_reserve_s else 0
		e = self._window_max(u, now)
		if view is not None and _num(view.bol) and view.bol > e:
			# Reported BOL above our command: not yet delivered, or another
			# writer. Either way it may be in force.
			e = view.bol
		return e

	@staticmethod
	def _eligible(view):
		if not view.connected:
			return False
		charging = _num(view.dc_current) and view.dc_current > ACTIVE_CURRENT_A
		# Unknown AC state counts as able to charge (costs utilisation only).
		return view.ac_connected is None or bool(view.ac_connected) or charging

	def _targets(self, now, budget, views):
		dt = None if self._prev_target_time() is None else now - self._prev_target_time()
		self._target_time = now
		eligible = []
		for v in views:
			u = self.units[v.service]
			u.eligible = self._eligible(v)
			u.target = 0
			# Demand estimate: low-pass filtered positive DC current.
			if _num(v.dc_current):
				d = max(0.0, v.dc_current)
				if u.demand is None or dt is None or dt <= 0:
					u.demand = d
				else:
					k = min(1.0, dt / DEMAND_FILTER_S)
					u.demand += (d - u.demand) * k
			if not u.eligible:
				u.donating = False
				u.under_since = None
				continue
			eligible.append((u, v))

		if not eligible or budget <= 0:
			for u, v in eligible:
				u.under_since = None
				u.donating = False
			return

		# Donation only makes sense with more than one eligible unit, and a
		# donor cap is applied only while another eligible unit is not itself
		# donating. When every unit under-uses its share (battery accepting
		# little) there is no recipient and capping would only lower the
		# aggregate. A recipient whose demand lags a raised command keeps its
		# status: becoming a donor needs DONATE_AFTER_S of sustained gap,
		# well beyond the plant settling time.
		multiple = len(eligible) > 1
		limits = []
		for u, v in eligible:
			limit = float(v.ram_limit) if _num(v.ram_limit) and v.ram_limit > 0 else float('inf')
			limits.append(limit)
			if multiple and u.demand is not None and _num(u.last):
				self._donation(u, now)
			else:
				u.donating = False
				u.under_since = None
				u.lower_since = None
		recipient = multiple and any(not u.donating for u, v in eligible)
		caps = [min(limit, float(u.donor_cap)) if recipient and u.donating else limit
			for (u, v), limit in zip(eligible, limits)]

		for (u, v), share in zip(eligible, self._waterfill(budget, caps)):
			u.target = int(floor(share))

	@staticmethod
	def _donation(u, now):
		""" Under-use donation with hysteresis. A unit that charges well
		    below its command for DONATE_AFTER_S keeps only its demand plus a
		    growth reserve. The cap rises at once with demand, falls only
		    after a sustained gap of more than DONATE_STEP_A, and the donation
		    ends as soon as the unit presses against its cap. """
		reserve = max(DONATE_RESERVE_A, DONATE_RESERVE_FRACTION * u.demand)
		wanted = int(ceil(u.demand + reserve))
		if u.donating:
			if u.demand >= u.donor_cap - RECLAIM_GAP_A:
				u.donating = False
				u.under_since = None
				u.lower_since = None
			elif wanted > u.donor_cap:
				u.donor_cap = wanted
				u.lower_since = None
			elif wanted < u.donor_cap - DONATE_STEP_A:
				if u.lower_since is None:
					u.lower_since = now
				elif now - u.lower_since >= DONATE_AFTER_S:
					u.donor_cap = wanted
					u.lower_since = None
			else:
				u.lower_since = None
		elif u.demand < u.last - DONATE_GAP_A:
			if u.under_since is None:
				u.under_since = now
			elif now - u.under_since >= DONATE_AFTER_S:
				u.donating = True
				u.donor_cap = wanted
				u.lower_since = None
		else:
			u.under_since = None

	def _prev_target_time(self):
		return getattr(self, '_target_time', None)

	@staticmethod
	def _waterfill(budget, caps):
		""" Equal shares of budget, none above its cap, with the unused part
		    of capped shares given to the rest. Sum <= budget. """
		n = len(caps)
		shares = [0.0] * n
		remaining = float(budget)
		open_ = list(range(n))
		while open_ and remaining > 1e-9:
			level = remaining / len(open_)
			capped = [i for i in open_ if caps[i] - shares[i] <= level]
			if not capped:
				for i in open_:
					shares[i] += level
				remaining = 0.0
				break
			for i in capped:
				remaining -= caps[i] - shares[i]
				shares[i] = caps[i]
			open_ = [i for i in open_ if i not in capped]
		return shares

	def _commit(self, now, budget, views):
		units = list(self.units.values())
		for u in units:
			u.exposure = self._exposure(u, views.get(u.service), now)

		commands = {}
		increases = []
		for u in units:
			if u.service not in views:
				continue
			if u.lost_since is not None:
				# Present on D-Bus but not connected: keep it at zero so that
				# it cannot start charging unaccounted when it returns. Its
				# reservation still counts against the budget.
				commands[u.service] = 0
				continue
			last = int(floor(u.last)) if _num(u.last) else 0
			if u.target <= last:
				commands[u.service] = u.target
			else:
				commands[u.service] = last
				increases.append(u)

		if increases:
			free = budget - sum(u.exposure for u in units)
			want = sum(u.target - commands[u.service] for u in increases)
			if free > 0 and want > 0:
				grant = min(1.0, free / float(want))
				for u in increases:
					extra = int(floor((u.target - commands[u.service]) * grant))
					commands[u.service] = min(u.target, commands[u.service] + extra)

		for u in units:
			if u.service in commands and u.lost_since is None:
				if commands[u.service] != u.last or not u.history:
					self._record(u, now, commands[u.service])
		return commands
