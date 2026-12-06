package notes

import (
	"context"
	"errors"
	"fmt"
	"time"

	"freelab/internal/awsapi"
)

const dynamoContentType = "application/x-amz-json-1.0"

// DynamoStore keeps notes in a DynamoDB table whose partition key is "id" (string).
//
// Free tier: the table uses provisioned capacity (5 RCU / 5 WCU), which sits
// inside DynamoDB's always-free allowance of 25 RCU, 25 WCU and 25 GB.
//
// Design note: List uses Scan, which reads the whole table. That's fine for a
// lab with a few hundred items. A real app would design keys around its access
// patterns and use Query, for example a "notes by user" partition key.
type DynamoStore struct {
	Client *awsapi.Client
	Table  string
	Now    func() time.Time
}

// attr is a DynamoDB string attribute value: {"S": "..."}.
type attr struct {
	S string `json:"S"`
}

func (s *DynamoStore) call(ctx context.Context, op string, in, out any) error {
	return s.Client.CallJSON(ctx, "dynamodb", "DynamoDB_20120810."+op, dynamoContentType, in, out)
}

// List implements Store.
func (s *DynamoStore) List(ctx context.Context) ([]Note, error) {
	var out struct {
		Items []map[string]attr `json:"Items"`
	}
	in := map[string]any{"TableName": s.Table, "Limit": 200}
	if err := s.call(ctx, "Scan", in, &out); err != nil {
		return nil, fmt.Errorf("scan notes: %w", err)
	}
	list := make([]Note, 0, len(out.Items))
	for _, item := range out.Items {
		created, _ := time.Parse(time.RFC3339Nano, item["created_at"].S)
		list = append(list, Note{ID: item["id"].S, Text: item["text"].S, CreatedAt: created})
	}
	sortNewestFirst(list)
	return list, nil
}

// Create implements Store.
func (s *DynamoStore) Create(ctx context.Context, text string) (Note, error) {
	text, err := Validate(text)
	if err != nil {
		return Note{}, err
	}
	now := time.Now
	if s.Now != nil {
		now = s.Now
	}
	n := Note{ID: NewID(), Text: text, CreatedAt: now().UTC()}
	in := map[string]any{
		"TableName": s.Table,
		"Item": map[string]attr{
			"id":         {S: n.ID},
			"text":       {S: n.Text},
			"created_at": {S: n.CreatedAt.Format(time.RFC3339Nano)},
		},
		// Never overwrite an existing item by accident.
		"ConditionExpression": "attribute_not_exists(id)",
	}
	if err := s.call(ctx, "PutItem", in, nil); err != nil {
		return Note{}, fmt.Errorf("put note: %w", err)
	}
	return n, nil
}

// Delete implements Store.
func (s *DynamoStore) Delete(ctx context.Context, id string) error {
	in := map[string]any{
		"TableName":           s.Table,
		"Key":                 map[string]attr{"id": {S: id}},
		"ConditionExpression": "attribute_exists(id)",
	}
	err := s.call(ctx, "DeleteItem", in, nil)
	var apiErr *awsapi.APIError
	if errors.As(err, &apiErr) && apiErr.Type == "ConditionalCheckFailedException" {
		return ErrNotFound
	}
	if err != nil {
		return fmt.Errorf("delete note: %w", err)
	}
	return nil
}

// Ping implements Store by describing the table.
func (s *DynamoStore) Ping(ctx context.Context) error {
	var out struct {
		Table struct {
			TableStatus string `json:"TableStatus"`
		} `json:"Table"`
	}
	if err := s.call(ctx, "DescribeTable", map[string]string{"TableName": s.Table}, &out); err != nil {
		return err
	}
	if out.Table.TableStatus != "ACTIVE" {
		return fmt.Errorf("table %s is %s", s.Table, out.Table.TableStatus)
	}
	return nil
}
