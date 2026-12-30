package request

// Request and model-loading protocol state machine (design 9.1).
// Touched only under the worker mutex; every interleaving is a sequence of these transitions.

Kind :: enum u8 {
	None,
	Rank,
	Check,
}

Model :: enum u8 {
	Off,
	Loading,
	Ready,
}

Task :: enum u8 {
	Wait,
	Open,
	Score,
	Stop,
}

Finish_Status :: enum u8 {
	Done,
	Cancelled,
	Deadline,
	Failed,
}

Delivery :: enum u8 {
	Drop,
	Status,
	Scores,
}

Publish_Outcome :: enum u8 {
	Refused,
	Queued,
}

Publish_Result :: struct {
	outcome:  Publish_Outcome,
	replaced: u32,
}

Finish_Result :: struct {
	delivery: Delivery,
	ticket:   u32,
	dropped:  u32,
}

Slots :: struct {
	waiting:            u32,
	running:            u32,
	waiting_kind:       Kind,
	running_kind:       Kind,
	latest:             u32,
	latest_invalidated: bool,
	generating:         bool,
	cancel:             bool,
	stopping:           bool,
	model:              Model,
	want:               u32,
	have:               u32,
	fails:              u8,
}

MAX_FAILS :: u8(3)
MAX_WANT :: u32(0xFFFFFFFF)

// Publish a new request ticket. Replaces any waiting request and cancels a running one.
// Typing (Rank) wins over Check. Refused when stopping, model is Off, or ticket is not newer.
@(raven_checked)
publish :: proc(s: ^Slots, ticket: u32, kind: Kind) -> Publish_Result {
	if s.stopping || s.model == .Off || kind == .None {
		return Publish_Result{outcome = .Refused, replaced = 0}
	}
	if ticket == 0 || ticket <= s.latest {
		return Publish_Result{outcome = .Refused, replaced = 0}
	}
	if kind == .Check {
		if (s.waiting != 0 && s.waiting_kind == .Rank) || (s.running != 0 && s.running_kind == .Rank) {
			return Publish_Result{outcome = .Refused, replaced = 0}
		}
	}
	prev := s.waiting
	s.waiting = ticket
	s.waiting_kind = kind
	s.latest = ticket
	s.latest_invalidated = false
	if s.running != 0 {
		s.cancel = true
	}
	return Publish_Result{outcome = .Queued, replaced = prev}
}

// Worker claims the next task: Stop if stopping, Open if want != have, Score if Ready and waiting, else Wait.
@(raven_checked)
take :: proc(s: ^Slots) -> Task {
	if s.running != 0 {
		return .Wait
	}
	if s.stopping {
		return .Stop
	}
	if s.want != s.have {
		return .Open
	}
	if s.model == .Ready && s.waiting != 0 {
		s.running = s.waiting
		s.running_kind = s.waiting_kind
		s.waiting = 0
		s.waiting_kind = .None
		s.cancel = false
		return .Score
	}
	return .Wait
}

// Transition a running Rank request from scoring into candidate generation.
// Allowed only while the running request is an uncancelled, non-generating Rank request
// (which by protocol invariants is the latest live ticket on a Ready model).
@(raven_checked)
begin_generate :: proc(s: ^Slots) -> bool {
	if s.running == 0 || s.running_kind != .Rank || s.generating || s.cancel {
		return false
	}
	s.generating = true
	return true
}

// Worker finishes the running scoring (or score-then-generate) request.
// Returns Drop if superseded or invalidated, Status if failed/late/cancelled/reloaded, Scores otherwise.
@(raven_checked)
finish :: proc(s: ^Slots, status: Finish_Status) -> Finish_Result {
	if s.running == 0 {
		return Finish_Result{delivery = .Drop, ticket = 0, dropped = 0}
	}
	ticket := s.running
	kind := s.running_kind
	was_cancel := s.cancel
	s.running = 0
	s.running_kind = .None
	s.generating = false
	s.cancel = false

	dropped: u32 = 0
	if s.model == .Ready {
		if status == .Failed {
			s.fails += 1
			if s.fails >= MAX_FAILS {
				s.model = .Off
				dropped = s.waiting
				s.waiting = 0
				s.waiting_kind = .None
			}
		} else if status == .Done {
			s.fails = 0
		}
	}

	if ticket != s.latest || kind == .None {
		return Finish_Result{delivery = .Drop, ticket = ticket, dropped = dropped}
	}
	if status != .Done || was_cancel || s.model != .Ready || s.have != s.want || s.stopping {
		return Finish_Result{delivery = .Status, ticket = ticket, dropped = dropped}
	}
	return Finish_Result{delivery = .Scores, ticket = ticket, dropped = dropped}
}

// Main thread requests a model reload (settings change).
// Raises want, sets Loading, clears fails, cancels running, and drops/returns any waiting ticket.
@(raven_checked)
reload :: proc(s: ^Slots) -> u32 {
	if s.stopping || s.want == MAX_WANT {
		return 0
	}
	s.want += 1
	s.model = .Loading
	s.fails = 0
	dropped := s.waiting
	s.waiting = 0
	s.waiting_kind = .None
	if s.running != 0 {
		s.cancel = true
	}
	return dropped
}

// Worker reports the outcome of opening model configuration `version`.
// Drops and returns any waiting ticket if opening failed on the latest version.
@(raven_checked)
opened :: proc(s: ^Slots, version: u32, ok: bool) -> u32 {
	if s.running != 0 || version == 0 || version > s.want {
		return 0
	}
	s.have = version
	if version != s.want {
		s.model = .Loading
		return 0
	}
	if ok && !s.stopping {
		s.model = .Ready
		s.fails = 0
		return 0
	}
	s.model = .Off
	dropped := s.waiting
	s.waiting = 0
	s.waiting_kind = .None
	return dropped
}

// Main thread invalidates a specific live or already-queued latest ticket.
@(raven_checked)
invalidate :: proc(s: ^Slots, ticket: u32) -> bool {
	if ticket == 0 {
		return false
	}
	if s.waiting == ticket {
		s.waiting = 0
		s.waiting_kind = .None
		s.latest_invalidated = true
		return true
	}
	if s.running == ticket && s.running_kind != .None && ticket == s.latest {
		s.running_kind = .None
		s.cancel = true
		s.latest_invalidated = true
		return true
	}
	if ticket == s.latest && !s.latest_invalidated {
		s.latest_invalidated = true
		return true
	}
	return false
}

// Main-thread delivery boundary check (design 9.1, 9.2):
// Re-evaluates a queued result just before exposing it to the recipient.
// Superseded or invalidated tickets become Drop; stopping, non-Scores, obsolete
// model configurations, or expired deadlines become Status with no scores exposed.
@(raven_checked)
deliver :: proc(
	s: ^Slots,
	ticket: u32,
	model_version: u32,
	initial: Delivery,
	expired: bool,
) -> Delivery {
	if initial == .Drop || ticket == 0 || ticket != s.latest || s.latest_invalidated {
		return .Drop
	}
	if initial != .Scores || s.stopping || expired {
		return .Status
	}
	if s.model != .Ready || s.have != s.want || model_version != s.want {
		return .Status
	}
	return .Scores
}

// Main thread requests worker shutdown. Drops and returns any waiting ticket and cancels running.
@(raven_checked)
stop :: proc(s: ^Slots) -> u32 {
	s.stopping = true
	dropped := s.waiting
	s.waiting = 0
	s.waiting_kind = .None
	if s.running != 0 {
		s.cancel = true
	}
	return dropped
}
