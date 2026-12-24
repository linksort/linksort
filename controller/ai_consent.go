package controller

import (
	"context"
	"net/http"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/model"
)

var errAIDeclined = errors.Str("AI consent declined")

func checkAIConsent(answer *model.AIConsent) error {
	if answer.Declined() {
		return errors.E(errors.Op("checkAIConsent"), errAIDeclined, http.StatusForbidden,
			errors.M{"code": "ai_consent_declined", "message": "AI is turned off for this account."})
	}

	return nil
}

// Work may outlive the request that authorized it. Recheck before sending
// content, and don't send anything if we can't read the current answer.
func currentAIConsent(ctx context.Context, store model.UserStore, user *model.User) error {
	answer, err := store.GetAIConsent(ctx, user.Key)
	if err != nil {
		return err
	}

	return checkAIConsent(answer)
}
