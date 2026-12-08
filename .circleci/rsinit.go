//go:build ignore

// rsinit waits for a MongoDB server to accept connections, initiates a
// single-member replica set (needed for transactions in tests), and waits
// until the member becomes primary. It is idempotent.
//
// Usage: go run .circleci/rsinit.go [-uri mongodb://localhost:27017] [-rs rs0] [-host localhost:27017]
package main

import (
	"context"
	"errors"
	"flag"
	"log"
	"time"

	"go.mongodb.org/mongo-driver/bson"
	"go.mongodb.org/mongo-driver/mongo"
	"go.mongodb.org/mongo-driver/mongo/options"
)

func main() {
	uri := flag.String("uri", "mongodb://localhost:27017/?directConnection=true", "connection string (direct)")
	rs := flag.String("rs", "rs0", "replica set name (must match mongod --replSet)")
	host := flag.String("host", "localhost:27017", "member host advertised in the replica set config")
	timeout := flag.Duration("timeout", 2*time.Minute, "overall timeout")
	flag.Parse()

	ctx, cancel := context.WithTimeout(context.Background(), *timeout)
	defer cancel()

	client, err := mongo.Connect(ctx, options.Client().ApplyURI(*uri).
		SetServerSelectionTimeout(2*time.Second))
	if err != nil {
		log.Fatalf("connect: %v", err)
	}
	defer client.Disconnect(context.Background())
	admin := client.Database("admin")

	// Wait for the server to accept connections.
	for {
		if err := client.Ping(ctx, nil); err == nil {
			break
		} else if ctx.Err() != nil {
			log.Fatalf("mongod not reachable: %v", err)
		}
		log.Print("waiting for mongod...")
		time.Sleep(time.Second)
	}

	cfg := bson.D{
		{Key: "_id", Value: *rs},
		{Key: "members", Value: bson.A{bson.D{{Key: "_id", Value: 0}, {Key: "host", Value: *host}}}},
	}
	err = admin.RunCommand(ctx, bson.D{{Key: "replSetInitiate", Value: cfg}}).Err()
	var cmdErr mongo.CommandError
	switch {
	case err == nil:
		log.Printf("replica set %q initiated with member %s", *rs, *host)
	case errors.As(err, &cmdErr) && cmdErr.Code == 23: // AlreadyInitialized
		log.Printf("replica set already initiated")
	default:
		log.Fatalf("replSetInitiate: %v", err)
	}

	// Wait until this member is primary so transactions work.
	for {
		var res struct {
			IsMaster bool `bson:"ismaster"`
		}
		err := admin.RunCommand(ctx, bson.D{{Key: "isMaster", Value: 1}}).Decode(&res)
		if err == nil && res.IsMaster {
			log.Print("member is primary; replica set ready")
			return
		}
		if ctx.Err() != nil {
			log.Fatalf("timed out waiting for primary (last err: %v)", err)
		}
		time.Sleep(500 * time.Millisecond)
	}
}
