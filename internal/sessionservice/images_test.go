package sessionservice_test

import (
	"bytes"
	"image"
	"image/jpeg"
	"image/png"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/sessionservice"
)

// screenshot returns a PNG of width by height.
func screenshot(t *testing.T, width, height int) *hubloov1.ImageAttachment {
	t.Helper()
	var b bytes.Buffer
	require.NoError(t, png.Encode(&b, image.NewGray(image.Rect(0, 0, width, height))))
	return &hubloov1.ImageAttachment{MediaType: "image/png", Data: b.Bytes()}
}

// photo returns a JPEG of width by height.
func photo(t *testing.T, width, height int) *hubloov1.ImageAttachment {
	t.Helper()
	var b bytes.Buffer
	require.NoError(t, jpeg.Encode(&b, image.NewGray(image.Rect(0, 0, width, height)), nil))
	return &hubloov1.ImageAttachment{MediaType: "image/jpeg", Data: b.Bytes()}
}

func TestSendGivesTheAgentTheImagesWithTheirPreviews(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	shot, picture := screenshot(t, 800, 400), photo(t, 30, 60)

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_2", Text: "What is wrong here?",
		Images: []*hubloov1.ImageAttachment{shot, picture},
	}))

	messages := run.messages()
	require.Len(t, messages, 2)
	images := messages[1].images
	require.Len(t, images, 2)
	assert.Equal(t, "image/png", images[0].MediaType)
	assert.Equal(t, shot.GetData(), images[0].Data)
	assert.Equal(t, "image/jpeg", images[0].Preview.GetMediaType())
	assert.Equal(t, int32(800), images[0].Preview.GetWidth())
	assert.Equal(t, int32(400), images[0].Preview.GetHeight())
	assert.Equal(t, picture.GetData(), images[1].Data)
	assert.Equal(t, int32(30), images[1].Preview.GetWidth())
}

func TestAMessageOfImagesAloneIsSent(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_2", Text: " ", Images: []*hubloov1.ImageAttachment{screenshot(t, 4, 4)},
	}))

	messages := run.messages()
	require.Len(t, messages, 2)
	assert.Len(t, messages[1].images, 1)
}

func TestSendRefusesImagesTheModelWouldNotTake(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	shot := screenshot(t, 4, 4)
	tests := map[string]*hubloov1.ImageAttachment{
		"another type":          {MediaType: "image/heic", Data: shot.GetData()},
		"another format":        {MediaType: "image/jpeg", Data: shot.GetData()},
		"too wide":              screenshot(t, 2001, 1),
		"bytes of no image":     {MediaType: "image/png", Data: []byte("hello")},
		"no bytes at all":       {MediaType: "image/png"},
		"bytes of another kind": {MediaType: "image/gif", Data: []byte("GIF89a")},
		"a broken body":         {MediaType: "image/png", Data: screenshot(t, 64, 64).GetData()[:60]},
	}
	for name, img := range tests {
		err := e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
			SessionId: s.GetId(), ClientMessageId: "msg_" + name, Text: "look", Images: []*hubloov1.ImageAttachment{img},
		})

		require.ErrorIs(t, err, sessionservice.ErrInvalidArgument, name)
		assert.Contains(t, err.Error(), "image", name)
	}
	assert.Len(t, run.messages(), 1, "no refused message reaches the agent")
}

func TestATextLongerThanItsBoundIsRefused(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	long := strings.Repeat("a", sessionservice.MaxText+1)

	err := e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_2", Text: long,
	})
	require.ErrorIs(t, err, sessionservice.ErrInvalidArgument)
	_, err = e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, ClientMessageId: "msg_9", Text: long,
	})
	require.ErrorIs(t, err, sessionservice.ErrInvalidArgument)

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_3", Text: long[:sessionservice.MaxText],
	}))
	assert.Len(t, run.messages(), 2, "a text at its bound is sent")
}

func TestCreateGivesTheFirstMessageItsImages(t *testing.T) {
	e := newEnv(t)

	_, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, ClientMessageId: "msg_1", Images: []*hubloov1.ImageAttachment{screenshot(t, 10, 10)},
	})

	require.NoError(t, err)
	sessionservice.WaitBehind(e.service)
	messages := e.exec.next(t).messages()
	require.Len(t, messages, 1)
	assert.Empty(t, messages[0].text)
	assert.Len(t, messages[0].images, 1)
	_, err = e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Images: []*hubloov1.ImageAttachment{{MediaType: "image/png"}},
	})
	require.ErrorIs(t, err, sessionservice.ErrInvalidArgument)
}

func TestAFirstMessageTheAgentNeverGotKeepsThePreviewsOfItsImages(t *testing.T) {
	e := newEnv(t)
	e.exec.failStarts(errBoom)

	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Text: "look", Images: []*hubloov1.ImageAttachment{screenshot(t, 600, 300)},
	})

	require.NoError(t, err)
	sessionservice.WaitBehind(e.service)
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	var kept *hubloov1.UserMessage
	for _, it := range items.GetItems() {
		if m := it.GetUserMessage(); m != nil {
			kept = m
		}
	}
	require.NotNil(t, kept)
	require.Len(t, kept.GetImages(), 1)
	assert.Equal(t, int32(600), kept.GetImages()[0].GetWidth())
	assert.NotEmpty(t, kept.GetImages()[0].GetData())
}

func TestAQueuedMessageGivenAgainCarriesThePreviewsOfItsImages(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	s, run := before.create(t)
	preview := &hubloov1.ImagePreview{MediaType: "image/jpeg", Data: []byte("small"), Width: 1200, Height: 900}
	queued := &hubloov1.Item{Id: "exec_q", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_q", Text: "later", Queued: true, Images: []*hubloov1.ImagePreview{preview},
	}}}
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: working},
		executor.ItemUpserted{Item: queued})
	before.frame(t, isItem)
	before.session(t, s.GetId(), inState(working))
	stopBefore(t, before)
	after := newEnvWith(t, db, fakeMachine{})

	require.NoError(t, after.service.Resume(t.Context()))
	sessionservice.WaitResumed(after.service)

	again := after.exec.next(t)
	require.Eventually(t, func() bool { return len(again.messages()) == 2 }, waitFor, time.Millisecond)
	assert.True(t, again.messages()[0].continued, "the agent goes on with its turn first")
	images := again.messages()[1].images
	require.Len(t, images, 1)
	assert.Equal(t, "image/jpeg", images[0].MediaType)
	assert.Equal(t, []byte("small"), images[0].Data)
	assert.True(t, proto.Equal(preview, images[0].Preview))
}
