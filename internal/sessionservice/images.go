package sessionservice

import (
	"fmt"

	"github.com/hubloo/hubloo/internal/attachment"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// MaxText is the most bytes the text of a message weighs: the bound the body of a request set
// before it took images, which a message of the user never came near.
const MaxText = 4 << 20

// checkText refuses the text of a message longer than MaxText.
func checkText(text string) error {
	if len(text) > MaxText {
		return fmt.Errorf("%w: the text of a message weighs at most %d bytes", ErrInvalidArgument, MaxText)
	}
	return nil
}

// checkImages checks the images of a message against the limits of the model and makes their
// previews, before anything is written: an image refused, with ErrInvalidArgument, leaves the
// session as it was. None when the message carries none.
func checkImages(attached []*hubloov1.ImageAttachment) ([]executor.Image, error) {
	if len(attached) == 0 {
		return nil, nil
	}
	if err := attachment.Check(attached); err != nil {
		return nil, fmt.Errorf("%w: %w", ErrInvalidArgument, err)
	}
	images := make([]executor.Image, 0, len(attached))
	for _, a := range attached {
		preview, err := attachment.Preview(a.GetMediaType(), a.GetData())
		if err != nil {
			return nil, fmt.Errorf("%w: %w", ErrInvalidArgument, err)
		}
		images = append(images, executor.Image{MediaType: a.GetMediaType(), Data: a.GetData(), Preview: preview})
	}
	return images, nil
}

// previews returns the previews of images, which the conversation keeps in their place; none when
// there are no images.
func previews(images []executor.Image) []*hubloov1.ImagePreview {
	if len(images) == 0 {
		return nil
	}
	out := make([]*hubloov1.ImagePreview, 0, len(images))
	for _, img := range images {
		out = append(out, img.Preview)
	}
	return out
}

// fromPreviews returns the images of a message the conversation kept, to give it again: its
// previews, the images themselves being kept nowhere but in the conversation of the agent that
// took them. None when the message carried none.
func fromPreviews(kept []*hubloov1.ImagePreview) []executor.Image {
	if len(kept) == 0 {
		return nil
	}
	images := make([]executor.Image, 0, len(kept))
	for _, p := range kept {
		images = append(images, executor.Image{MediaType: p.GetMediaType(), Data: p.GetData(), Preview: p})
	}
	return images
}
