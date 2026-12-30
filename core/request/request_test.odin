#+test
package request

import "core:testing"

@(test)
test_request_lifecycle :: proc(t: ^testing.T) {
	s := Slots{model = .Loading, want = 1}

	// Worker opens initial model
	testing.expect_value(t, take(&s), Task.Open)
	testing.expect_value(t, opened(&s, 1, true), u32(0))
	testing.expect_value(t, s.model, Model.Ready)

	// Publish and score a Rank request
	r1 := publish(&s, 1, .Rank)
	testing.expect_value(t, r1, Publish_Result{outcome = .Queued, replaced = 0})
	testing.expect_value(t, take(&s), Task.Score)
	testing.expect_value(t, s.running, u32(1))

	// Check cannot displace running Rank
	r2 := publish(&s, 2, .Check)
	testing.expect_value(t, r2, Publish_Result{outcome = .Refused, replaced = 0})

	// Finish delivers Scores
	f1 := finish(&s, .Done)
	testing.expect_value(t, f1, Finish_Result{delivery = .Scores, ticket = 1, dropped = 0})
}

@(test)
test_reload_during_open_and_three_failures :: proc(t: ^testing.T) {
	s := Slots{model = .Loading, want = 1}

	testing.expect_value(t, take(&s), Task.Open)
	// Publish while loading
	testing.expect_value(t, publish(&s, 1, .Rank).outcome, Publish_Outcome.Queued)
	// Reload drops waiting ticket and bumps want
	testing.expect_value(t, reload(&s), u32(1))
	testing.expect_value(t, s.want, u32(2))
	// First open finishes for version 1 -> stays Loading
	testing.expect_value(t, opened(&s, 1, true), u32(0))
	testing.expect_value(t, s.model, Model.Loading)
	// Worker takes Open again for version 2
	testing.expect_value(t, take(&s), Task.Open)
	testing.expect_value(t, opened(&s, 2, true), u32(0))
	testing.expect_value(t, s.model, Model.Ready)

	// Three consecutive failures switch model Off
	for i in u32(2) ..= u32(4) {
		testing.expect_value(t, publish(&s, i, .Rank).outcome, Publish_Outcome.Queued)
		testing.expect_value(t, take(&s), Task.Score)
		f := finish(&s, .Failed)
		testing.expect_value(t, f.delivery, Delivery.Status)
	}
	testing.expect_value(t, s.model, Model.Off)
	testing.expect_value(t, publish(&s, 5, .Rank).outcome, Publish_Outcome.Refused)

	// Reload clears fails and re-enters Loading
	testing.expect_value(t, reload(&s), u32(0))
	testing.expect_value(t, s.fails, u8(0))
	testing.expect_value(t, s.model, Model.Loading)
}

@(test)
test_deliver_boundary_and_queued_invalidation :: proc(t: ^testing.T) {
	s := Slots{model = .Ready, want = 1, have = 1}

	// Ticket 1 finishes with Scores -> valid delivery under version 1.
	testing.expect_value(t, publish(&s, 1, .Rank).outcome, Publish_Outcome.Queued)
	testing.expect_value(t, take(&s), Task.Score)
	f1 := finish(&s, .Done)
	testing.expect_value(t, f1.delivery, Delivery.Scores)
	testing.expect_value(t, deliver(&s, 1, 1, .Scores, false), Delivery.Scores)

	// Expired in queue -> downgraded to Status.
	testing.expect_value(t, deliver(&s, 1, 1, .Scores, true), Delivery.Status)
	// Non-Scores initial delivery stays Status.
	testing.expect_value(t, deliver(&s, 1, 1, .Status, false), Delivery.Status)
	// Initial Drop stays Drop.
	testing.expect_value(t, deliver(&s, 1, 1, .Drop, false), Delivery.Drop)
	// Wrong model version -> downgraded to Status.
	testing.expect_value(t, deliver(&s, 1, 0, .Scores, false), Delivery.Status)

	// Invalidate ticket 1 AFTER finish while still latest -> true once, false second time, deliver -> Drop.
	testing.expect(t, invalidate(&s, 1))
	testing.expect(t, !invalidate(&s, 1))
	testing.expect_value(t, deliver(&s, 1, 1, .Scores, false), Delivery.Drop)
	testing.expect_value(t, deliver(&s, 1, 1, .Status, false), Delivery.Drop)

	// Publish ticket 2 resets latest_invalidated and supersedes ticket 1.
	testing.expect_value(t, publish(&s, 2, .Rank).outcome, Publish_Outcome.Queued)
	testing.expect_value(t, take(&s), Task.Score)
	testing.expect_value(t, finish(&s, .Done).delivery, Delivery.Scores)
	testing.expect_value(t, deliver(&s, 1, 1, .Scores, false), Delivery.Drop)
	testing.expect_value(t, deliver(&s, 2, 1, .Scores, false), Delivery.Scores)

	// Model reload (Loading, then Ready at version 2) downgrades old version-1 Scores to Status.
	testing.expect_value(t, reload(&s), u32(0))
	testing.expect_value(t, deliver(&s, 2, 1, .Scores, false), Delivery.Status)
	testing.expect_value(t, take(&s), Task.Open)
	testing.expect_value(t, opened(&s, 2, true), u32(0))
	testing.expect_value(t, s.model, Model.Ready)
	testing.expect_value(t, deliver(&s, 2, 1, .Scores, false), Delivery.Status)

	// Stopping downgrades Scores to Status.
	testing.expect_value(t, publish(&s, 3, .Rank).outcome, Publish_Outcome.Queued)
	testing.expect_value(t, take(&s), Task.Score)
	testing.expect_value(t, finish(&s, .Done).delivery, Delivery.Scores)
	testing.expect_value(t, deliver(&s, 3, 2, .Scores, false), Delivery.Scores)
	_ = stop(&s)
	testing.expect_value(t, deliver(&s, 3, 2, .Scores, false), Delivery.Status)
}

@(test)
test_score_then_generate_cancel_and_late :: proc(t: ^testing.T) {
	s := Slots{model = .Ready, want = 1, have = 1}

	// Cannot begin generation while idle.
	testing.expect(t, !begin_generate(&s))

	// Check requests cannot enter generation.
	testing.expect_value(t, publish(&s, 1, .Check).outcome, Publish_Outcome.Queued)
	testing.expect_value(t, take(&s), Task.Score)
	testing.expect(t, !begin_generate(&s))
	testing.expect_value(t, finish(&s, .Done).delivery, Delivery.Scores)

	// Rank request scores, enters generation once, and finishes with Scores.
	testing.expect_value(t, publish(&s, 2, .Rank).outcome, Publish_Outcome.Queued)
	testing.expect_value(t, take(&s), Task.Score)
	testing.expect(t, begin_generate(&s))
	testing.expect_value(t, s.generating, true)
	testing.expect(t, !begin_generate(&s)) // second call rejected
	f2 := finish(&s, .Done)
	testing.expect_value(t, f2.delivery, Delivery.Scores)
	testing.expect_value(t, s.generating, false)

	// Cancelled during scoring -> begin_generate refused.
	testing.expect_value(t, publish(&s, 3, .Rank).outcome, Publish_Outcome.Queued)
	testing.expect_value(t, take(&s), Task.Score)
	testing.expect_value(t, publish(&s, 4, .Rank).outcome, Publish_Outcome.Queued)
	testing.expect(t, s.cancel)
	testing.expect(t, !begin_generate(&s))
	testing.expect_value(t, finish(&s, .Cancelled).delivery, Delivery.Drop)

	// Cancelled during generation by newer publish -> finish drops superseded ticket.
	testing.expect_value(t, take(&s), Task.Score)
	testing.expect(t, begin_generate(&s))
	testing.expect_value(t, publish(&s, 5, .Rank).outcome, Publish_Outcome.Queued)
	testing.expect(t, s.cancel)
	testing.expect_value(t, finish(&s, .Cancelled).delivery, Delivery.Drop)
	testing.expect_value(t, s.generating, false)

	// Late generation (Deadline) -> finish delivers Status, not Scores.
	testing.expect_value(t, take(&s), Task.Score)
	testing.expect(t, begin_generate(&s))
	f5 := finish(&s, .Deadline)
	testing.expect_value(t, f5.delivery, Delivery.Status)
	testing.expect_value(t, s.generating, false)
	testing.expect_value(t, s.fails, u8(0))
}
