// Package cloud is the devbox tool's Google Cloud side: the workspace's VM,
// its instance templates, and its data disk, through the Compute Engine API.
package cloud

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"os/exec"
	"regexp"
	"sort"
	"strings"
	"time"

	compute "cloud.google.com/go/compute/apiv1"
	"cloud.google.com/go/compute/apiv1/computepb"
	"golang.org/x/oauth2"
	"golang.org/x/oauth2/google"
	"google.golang.org/api/googleapi"
	"google.golang.org/api/iterator"
	"google.golang.org/api/option"
	"google.golang.org/protobuf/proto"

	"github.com/pfenerty/cloudlab-iac/internal/config"
)

// Disk is what status shows of the data disk.
type Disk struct {
	Name   string
	SizeGB int64
	// Users are the names of the instances it's attached to.
	Users []string
}

// Cloud is everything the Mac side does in Google Cloud. The CLI tests fake
// it.
type Cloud interface {
	// InstanceStatus is the VM's status (RUNNING, TERMINATED, ...), or ""
	// when it doesn't exist.
	InstanceStatus(ctx context.Context) (string, error)
	// LatestTemplate is the newest instance template named <name>-<digits>,
	// or "" when there's none.
	LatestTemplate(ctx context.Context) (string, error)
	// TemplateConfig is the devbox-config document in a template's metadata,
	// or nil when the template has none (one from before the contract).
	TemplateConfig(ctx context.Context, template string) (*config.Config, error)
	CreateInstance(ctx context.Context, template string) error
	// DeleteInstance deletes the VM and keeps every disk but its boot disk.
	DeleteInstance(ctx context.Context) error
	Disk(ctx context.Context, name string) (*Disk, error)
	Snapshot(ctx context.Context, disk, snapshot string) error
}

// GCE is Cloud on the Compute Engine API, for one VM.
type GCE struct {
	Project, Zone, Name string

	instances *compute.InstancesClient
	templates *compute.InstanceTemplatesClient
	disks     *compute.DisksClient
}

// New connects to Compute Engine for the VM named name. It authenticates
// as gcloud's logged-in account when gcloud is on PATH (as scripts/devbox
// did), else with Application Default Credentials.
func New(ctx context.Context, project, zone, name string) (*GCE, error) {
	var opts []option.ClientOption
	if _, err := exec.LookPath("gcloud"); err == nil {
		opts = append(opts, option.WithTokenSource(oauth2.ReuseTokenSource(nil, gcloudTokens{})))
	} else if _, err := google.FindDefaultCredentials(ctx, compute.DefaultAuthScopes()...); err != nil {
		return nil, fmt.Errorf("no Google credentials: install gcloud and log in, or set up Application Default Credentials: %w", err)
	}
	g := &GCE{Project: project, Zone: zone, Name: name}
	var err error
	if g.instances, err = compute.NewInstancesRESTClient(ctx, opts...); err != nil {
		return nil, err
	}
	if g.templates, err = compute.NewInstanceTemplatesRESTClient(ctx, opts...); err != nil {
		return nil, err
	}
	if g.disks, err = compute.NewDisksRESTClient(ctx, opts...); err != nil {
		return nil, err
	}
	return g, nil
}

// Close closes the clients.
func (g *GCE) Close() error {
	return errors.Join(g.instances.Close(), g.templates.Close(), g.disks.Close())
}

// gcloudTokens is an oauth2.TokenSource on `gcloud auth print-access-token`.
// gcloud doesn't say when a token expires; it lasts an hour, so this one is
// treated as good for 30 minutes.
type gcloudTokens struct{}

func (gcloudTokens) Token() (*oauth2.Token, error) {
	out, err := exec.Command("gcloud", "auth", "print-access-token", "--quiet").Output()
	if err != nil {
		var ee *exec.ExitError
		if errors.As(err, &ee) {
			return nil, fmt.Errorf("gcloud auth print-access-token: %s (gcloud auth login?)", strings.TrimSpace(string(ee.Stderr)))
		}
		return nil, err
	}
	return &oauth2.Token{AccessToken: strings.TrimSpace(string(out)), Expiry: time.Now().Add(30 * time.Minute)}, nil
}

func notFound(err error) bool {
	var ae *googleapi.Error
	return errors.As(err, &ae) && ae.Code == http.StatusNotFound
}

func (g *GCE) InstanceStatus(ctx context.Context) (string, error) {
	inst, err := g.instances.Get(ctx, &computepb.GetInstanceRequest{Project: g.Project, Zone: g.Zone, Instance: g.Name})
	if notFound(err) {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	return inst.GetStatus(), nil
}

// TemplateNameRe matches the templates the workspace module makes for name
// (name_prefix "<name>-" plus Terraform's timestamp suffix).
func TemplateNameRe(name string) *regexp.Regexp {
	return regexp.MustCompile("^" + regexp.QuoteMeta(name) + "-[0-9]+$")
}

func (g *GCE) LatestTemplate(ctx context.Context) (string, error) {
	re := TemplateNameRe(g.Name)
	type tmpl struct{ name, created string }
	var found []tmpl
	it := g.templates.List(ctx, &computepb.ListInstanceTemplatesRequest{Project: g.Project})
	for {
		t, err := it.Next()
		if err == iterator.Done {
			break
		}
		if err != nil {
			return "", err
		}
		if re.MatchString(t.GetName()) {
			found = append(found, tmpl{t.GetName(), t.GetCreationTimestamp()})
		}
	}
	if len(found) == 0 {
		return "", nil
	}
	// RFC 3339 timestamps in one zone sort as strings.
	sort.Slice(found, func(i, j int) bool { return found[i].created > found[j].created })
	return found[0].name, nil
}

func (g *GCE) TemplateConfig(ctx context.Context, template string) (*config.Config, error) {
	t, err := g.templates.Get(ctx, &computepb.GetInstanceTemplateRequest{Project: g.Project, InstanceTemplate: template})
	if err != nil {
		return nil, err
	}
	for _, item := range t.GetProperties().GetMetadata().GetItems() {
		if item.GetKey() == config.MetadataKey {
			return config.Parse([]byte(item.GetValue()), config.Options{})
		}
	}
	return nil, nil
}

func (g *GCE) CreateInstance(ctx context.Context, template string) error {
	op, err := g.instances.Insert(ctx, &computepb.InsertInstanceRequest{
		Project:                g.Project,
		Zone:                   g.Zone,
		SourceInstanceTemplate: proto.String(fmt.Sprintf("projects/%s/global/instanceTemplates/%s", g.Project, template)),
		InstanceResource:       &computepb.Instance{Name: proto.String(g.Name)},
	})
	if err != nil {
		return err
	}
	return op.Wait(ctx)
}

func (g *GCE) DeleteInstance(ctx context.Context) error {
	inst, err := g.instances.Get(ctx, &computepb.GetInstanceRequest{Project: g.Project, Zone: g.Zone, Instance: g.Name})
	if notFound(err) {
		return nil
	}
	if err != nil {
		return err
	}
	// Like gcloud's --keep-disks=data: the template already attaches the
	// data disk with auto-delete off, but make sure before deleting.
	for _, d := range inst.GetDisks() {
		if d.GetBoot() || !d.GetAutoDelete() {
			continue
		}
		op, err := g.instances.SetDiskAutoDelete(ctx, &computepb.SetDiskAutoDeleteInstanceRequest{
			Project: g.Project, Zone: g.Zone, Instance: g.Name,
			DeviceName: d.GetDeviceName(), AutoDelete: false,
		})
		if err != nil {
			return fmt.Errorf("keeping disk %s: %w", d.GetDeviceName(), err)
		}
		if err := op.Wait(ctx); err != nil {
			return fmt.Errorf("keeping disk %s: %w", d.GetDeviceName(), err)
		}
	}
	op, err := g.instances.Delete(ctx, &computepb.DeleteInstanceRequest{Project: g.Project, Zone: g.Zone, Instance: g.Name})
	if err != nil {
		return err
	}
	return op.Wait(ctx)
}

func (g *GCE) Disk(ctx context.Context, name string) (*Disk, error) {
	d, err := g.disks.Get(ctx, &computepb.GetDiskRequest{Project: g.Project, Zone: g.Zone, Disk: name})
	if err != nil {
		return nil, err
	}
	users := make([]string, 0, len(d.GetUsers()))
	for _, u := range d.GetUsers() {
		users = append(users, u[strings.LastIndex(u, "/")+1:])
	}
	return &Disk{Name: d.GetName(), SizeGB: d.GetSizeGb(), Users: users}, nil
}

func (g *GCE) Snapshot(ctx context.Context, disk, snapshot string) error {
	op, err := g.disks.CreateSnapshot(ctx, &computepb.CreateSnapshotDiskRequest{
		Project: g.Project, Zone: g.Zone, Disk: disk,
		SnapshotResource: &computepb.Snapshot{Name: proto.String(snapshot)},
	})
	if err != nil {
		return err
	}
	return op.Wait(ctx)
}
