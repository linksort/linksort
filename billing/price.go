package billing

import (
	"context"
	"sync"
	"time"

	"github.com/linksort/linksort/log"
	"github.com/linksort/linksort/model"
)

const (
	// PriceTTL is how long a fetched price is shown before it is refreshed
	// in the background. A Stripe Price's amount cannot change; a new price
	// means a new STRIPE_PRICE_ID, so this only needs to catch edits such
	// as deactivation.
	PriceTTL = time.Hour
	// priceRetry is how long to wait after a failed fetch before trying
	// again.
	priceRetry = time.Minute
	// priceTimeout bounds a fetch.
	priceTimeout = 5 * time.Second
)

// PriceCache keeps the configured price so that showing it costs no request
// to the provider. Price never blocks on the provider once a price has been
// fetched; before that (right after startup, see Warm) it waits for at most
// priceTimeout, and at most once per priceRetry.
type PriceCache struct {
	Provider Provider
	PriceID  string

	mu         sync.Mutex
	price      *model.Price
	fetchedAt  time.Time
	failedAt   time.Time
	refreshing bool
}

// Warm fetches the price now. Call it at startup.
func (c *PriceCache) Warm(ctx context.Context) {
	c.mu.Lock()
	c.refreshing = true
	c.mu.Unlock()
	c.refresh(ctx)
}

// Price returns the cached price, or nil if it is not known.
func (c *PriceCache) Price() *model.Price {
	if c == nil || c.Provider == nil || c.PriceID == "" {
		return nil
	}

	c.mu.Lock()
	price := c.price
	stale := time.Since(c.fetchedAt) > PriceTTL
	canTry := !c.refreshing && time.Since(c.failedAt) > priceRetry

	if price == nil && canTry {
		c.refreshing = true
		c.mu.Unlock()
		c.refresh(context.Background())

		c.mu.Lock()
		defer c.mu.Unlock()

		return copyPrice(c.price)
	}

	if stale && canTry {
		c.refreshing = true
		go c.refresh(context.Background())
	}
	c.mu.Unlock()

	return copyPrice(price)
}

func (c *PriceCache) refresh(ctx context.Context) {
	ctx, cancel := context.WithTimeout(ctx, priceTimeout)
	defer cancel()

	p, err := c.Provider.GetPrice(ctx, c.PriceID)

	c.mu.Lock()
	defer c.mu.Unlock()

	c.refreshing = false

	if err != nil {
		c.failedAt = time.Now()
		log.Printf("billing: failed to fetch price %s: %v", c.PriceID, err)

		return
	}

	c.price = p
	c.fetchedAt = time.Now()
}

func copyPrice(p *model.Price) *model.Price {
	if p == nil {
		return nil
	}

	cp := *p

	return &cp
}
