// Package payload provides utilities for dealing with HTTP request and response payloads.
// It integrates with sibling packages log and errors.
package payload

import (
	"context"
	"encoding/json"
	"fmt"
	"html"
	"io"
	"net/http"
	"reflect"
	"strings"

	"github.com/go-playground/validator"
	"github.com/microcosm-cc/bluemonday"

	"github.com/linksort/linksort/errors"
	"github.com/linksort/linksort/log"
)

// nolint
var (
	encodedErrResp []byte = json.RawMessage(`{"message":"Something has gone wrong"}`)
	v                     = validator.New()
)

// nolint
func init() {
	v.RegisterTagNameFunc(func(fld reflect.StructField) string {
		name := strings.SplitN(fld.Tag.Get("json"), ",", 2)[0]

		if name == "-" {
			return ""
		}

		return name
	})
}

// StatusClientClosedRequest is the status of a request that the client
// abandoned before it could be answered. It is borrowed from nginx, as HTTP
// itself has no status for a response that nobody is waiting for.
const StatusClientClosedRequest = 499

// ClientReporter provides information about an error such that client and
// server errors can be distinguished and handled appropriately.
type ClientReporter interface {
	error
	Message() map[string]string
	Status() int
}

type Error struct {
	Message string `json:"message"`
}

// WriteError writes an appropriate error response to the given response
// writer. If the given error implements ClientReport, then the values from
// ErrorReport() and StatusCode() are written to the response, except in
// the case of a 5XX error, where the error is logged and a default message is
// written to the response.
func WriteError(w http.ResponseWriter, r *http.Request, e error) {
	if cr, ok := ReportError(r.Context(), e); ok {
		Write(w, r, cr.Message(), cr.Status())

		return
	}

	WriteInternalServerError(w)
}

// ReportError logs the given error and tells whether it is one that the
// client should hear about: if so, it is returned as a ClientReporter, whose
// message and status are meant for the client. Any other error, including a
// ClientReporter with a 5XX status, triggers an alarm and should be reported
// to the client in general terms only.
//
// The exception is an error that comes from the client canceling the request
// that ctx belongs to, usually by disconnecting. That is the client's doing
// and nothing to raise an alarm about, so it is reported as a
// StatusClientClosedRequest.
func ReportError(ctx context.Context, e error) (ClientReporter, bool) {
	// Both must hold. A cancellation in the error alone is one of our own,
	// and one in the context alone means that something else went wrong
	// around the time that the client left. A timeout is neither.
	if errors.Is(e, context.Canceled) && errors.Is(ctx.Err(), context.Canceled) {
		e = errors.E(errors.Op("payload.ReportError"), e, StatusClientClosedRequest,
			errors.M{"message": "Client closed request"})
	}

	// nolint
	if cr, ok := e.(ClientReporter); ok && cr.Status() < http.StatusInternalServerError {
		log.FromContext(ctx).Print(cr.Error())

		return cr, true
	}

	log.AlarmWithContext(ctx, e)

	return nil, false
}

// Read unmarshals the payload from the incoming request to the given sturct pointer.
func Read(dst interface{}, r *http.Request) error {
	decoder := json.NewDecoder(r.Body)
	decoder.DisallowUnknownFields()

	if err := decoder.Decode(dst); err != nil {
		return errors.E(errors.Op("payload.Read"), http.StatusBadRequest, err,
			map[string]string{"message": "Could not decode request body"})
	}

	return nil
}

// Write writes the given payload to the response. If the payload
// cannot be marshaled, a 500 error is written instead. If the writer
// cannot be written to, then this function panics.
func Write(w http.ResponseWriter, r *http.Request, payload interface{}, status int) {
	op := errors.Op("payload.Write")

	if payload == nil {
		w.WriteHeader(status)

		return
	}

	encoded, err := json.Marshal(payload)
	if err != nil {
		log.AlarmWithContext(r.Context(), errors.E(op, err))
		WriteInternalServerError(w)
	} else {
		w.Header().Add("Content-Type", "application/json")
		w.WriteHeader(status)

		_, err := w.Write(encoded)
		if err != nil {
			if errors.Is(err, io.ErrClosedPipe) {
				// ignore
			} else {
				panic(errors.E(op, err))
			}
		}
	}
}

// Valid sanitizes the string fields of the given struct, and of the structs
// that are embedded in it, and then validates it.
func Valid(dst interface{}) error {
	sanitize(reflect.ValueOf(dst).Elem())

	err := v.Struct(dst)
	if err == nil {
		return nil
	}

	userFacingErrors := make(errors.M)

	// nolint
	for _, err := range err.(validator.ValidationErrors) {
		fieldName := err.Field()

		switch err.Tag() {
		case "required":
			userFacingErrors[fieldName] = "This field is required."
		case "min":
			if err.Type().Kind() == reflect.String {
				userFacingErrors[fieldName] =
					fmt.Sprintf("This field must be at least %s characters long.", err.Param())
			} else {
				userFacingErrors[fieldName] =
					fmt.Sprintf("This value does not meet the minimum of %s.", err.Param())
			}
		case "max":
			if err.Type().Kind() == reflect.String {
				userFacingErrors[fieldName] =
					fmt.Sprintf("This field must be less than %s characters long.", err.Param())
			} else {
				userFacingErrors[fieldName] =
					fmt.Sprintf("This value exceeds the maximum of %s.", err.Param())
			}
		case "email":
			userFacingErrors[fieldName] = "This isn't a valid email."
		default:
			userFacingErrors[fieldName] = "This is not valid."
		}
	}

	return errors.E(errors.Op("payload.Valid"), err, userFacingErrors, http.StatusBadRequest)
}

func sanitize(rv reflect.Value) {
	for i := 0; i < rv.NumField(); i++ {
		field := rv.Type().Field(i)

		if field.Anonymous && field.Type.Kind() == reflect.Struct {
			sanitize(rv.Field(i))

			continue
		}

		val, ok := rv.Field(i).Interface().(string)
		if !ok {
			continue
		}

		switch field.Name {
		case "Password":
			// Do nothing.
		case "Corpus":
			val = html.UnescapeString(bluemonday.UGCPolicy().Sanitize(val))
		default:
			val = strings.TrimSpace(val)
			val = html.UnescapeString(bluemonday.StrictPolicy().Sanitize(val))
		}

		if rv.Field(i).CanSet() {
			rv.Field(i).SetString(val)
		}
	}
}

// ReadValid is equivalent to calling Read followed by Valid.
func ReadValid(dst interface{}, r *http.Request) error {
	op := errors.Op("payload.ReadValid")

	if err := Read(dst, r); err != nil {
		return errors.E(op, err)
	}

	if err := Valid(dst); err != nil {
		return errors.E(op, err)
	}

	return nil
}

// WriteInternalServerError writes a generic 500 for an already reported error.
func WriteInternalServerError(w http.ResponseWriter) {
	w.Header().Add("Content-Type", "application/json")
	w.WriteHeader(http.StatusInternalServerError)

	if _, err := w.Write(encodedErrResp); err != nil {
		panic(errors.E(errors.Op("payload.WriteInternalServerError"), err))
	}
}
