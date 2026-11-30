package api

import (
	"net/http"
	"strings"

	"github.com/rs/zerolog"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// ContentTypeProtobuf is the media type of a binary protobuf body, which the app asks for.
const ContentTypeProtobuf = "application/x-protobuf"

// contentTypeJSON is the media type of a JSON body, the default for anyone else.
const contentTypeJSON = "application/json"

var jsonOptions = protojson.MarshalOptions{UseProtoNames: true, EmitUnpopulated: true}

// encoder writes the messages of the API in the encoding the request asked for.
type encoder struct {
	log zerolog.Logger
}

// wantsProtobuf tells whether the request asks for binary protobuf rather than JSON.
func wantsProtobuf(r *http.Request) bool {
	return strings.Contains(r.Header.Get("Accept"), ContentTypeProtobuf)
}

// message writes msg with the status, in protobuf or JSON.
func (e encoder) message(w http.ResponseWriter, r *http.Request, status int, msg proto.Message) {
	var (
		body []byte
		err  error
	)
	contentType := contentTypeJSON
	if wantsProtobuf(r) {
		contentType = ContentTypeProtobuf
		body, err = proto.Marshal(msg)
	} else {
		body, err = jsonOptions.Marshal(msg)
	}
	if err != nil {
		e.log.Error().Err(err).Msg("encode the response")
		http.Error(w, "INTERNAL", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", contentType)
	w.WriteHeader(status)
	if _, err := w.Write(body); err != nil {
		e.log.Warn().Err(err).Msg("write the response")
	}
}

// error writes the error envelope with the status, its stable code and a sentence.
func (e encoder) error(w http.ResponseWriter, r *http.Request, status int, code, message string) {
	e.message(w, r, status, &hubloov1.Error{Code: code, Message: message})
}
