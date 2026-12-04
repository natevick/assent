package main

import (
	"encoding/json"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

type swiftPreview struct {
	mu     sync.Mutex
	fx     *fixture
	push   string
	alerts []map[string]any
	codes  []map[string]any
	listed sync.Once
	down   bool
	sender *fakeDeviceSender
	native *DeviceNotifier
	tf     *termFixture
	env    []string
	held   bool
	starts int
	shows  int
	hold   time.Duration
	net    string
	asked  int
	made   int
	nonces map[string]bool
	paths  []string
}

func (p *swiftPreview) setNet(q map[string][]string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if len(q["reset"]) > 0 {
		p.asked, p.made, p.nonces, p.paths = 0, 0, map[string]bool{}, nil
	}
	p.net = ""
	if len(q["unlock"]) > 0 {
		p.net = q["unlock"][0]
	}
}

func (p *swiftPreview) netMode() string {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.net
}

func (p *swiftPreview) once(mode string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.net == mode {
		p.net = ""
	}
}

func drop(w http.ResponseWriter) {
	conn, _, err := w.(http.Hijacker).Hijack()
	if err == nil {
		_ = conn.Close()
	}
}

func (p *swiftPreview) serve(w http.ResponseWriter, r *http.Request) {
	unlock := r.URL.Path == "/api/device/unlock"
	p.mu.Lock()
	p.paths = append(p.paths, r.URL.Path)
	mode := p.net
	if unlock {
		p.asked++
		p.nonces[r.Header.Get(deviceNonceHeader)] = true
	}
	p.mu.Unlock()
	if !unlock {
		p.fx.handler.ServeHTTP(w, r)
		return
	}
	switch mode {
	case "refuse":
		drop(w)
		return
	case "busy":
		p.once("busy")
		w.WriteHeader(http.StatusServiceUnavailable)
		return
	}
	rec := httptest.NewRecorder()
	p.fx.handler.ServeHTTP(rec, r)
	if rec.Code == http.StatusOK {
		p.mu.Lock()
		p.made++
		p.mu.Unlock()
	}
	if mode == "lose" {
		p.once("lose")
		drop(w)
		return
	}
	for i := 0; mode == "hold" && p.netMode() == "hold" && i < 300; i++ {
		time.Sleep(100 * time.Millisecond)
	}
	for k, v := range rec.Header() {
		w.Header()[k] = v
	}
	w.WriteHeader(rec.Code)
	_, _ = w.Write(rec.Body.Bytes())
}

func (p *swiftPreview) posted(path string) {
	p.mu.Lock()
	wait := time.Duration(0)
	switch path {
	case "/api/device/session/new":
		p.starts++
	case "/api/device/session/show":
		p.shows++
		wait = p.hold
	}
	p.mu.Unlock()
	time.Sleep(wait)
}

func (p *swiftPreview) sessions(q map[string][]string) {
	p.tf.herdr.extraEnv = append(slices.Clone(p.env), q["env"]...)
	p.tf.herdr.WithMux(muxRex, "broker-rex")
	if slices.Contains(q["mux"], "herdr") {
		p.tf.herdr.WithMux("herdr", "herdr")
	}
	p.tf.app.agents = slices.Clone(defaultSessionAgents)
	if slices.Contains(q["agents"], "none") {
		p.tf.app.agents = []string{}
	}
	ios := "ok"
	if len(q["ios"]) > 0 {
		ios = q["ios"][0]
	}
	p.tf.dir.write("ios.txt", ios)
	_ = os.Remove(filepath.Join(p.tf.dir.dir, "calls.jsonl"))
	p.mu.Lock()
	defer p.mu.Unlock()
	p.starts, p.shows, p.hold = 0, 0, 0
	if len(q["hold"]) > 0 {
		ms, _ := strconv.Atoi(q["hold"][0])
		p.hold = time.Duration(ms) * time.Millisecond
	}
}

func (p *swiftPreview) isDown() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.down
}

func (p *swiftPreview) setDown(down bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.down = down
}

func (p *swiftPreview) keepDown() {
	for {
		if p.isDown() {
			p.fx.fb.dropConn()
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func (p *swiftPreview) pushed(kind, id string) bool {
	p.sender.mu.Lock()
	defer p.sender.mu.Unlock()
	return slices.ContainsFunc(p.sender.calls, func(c sentDevicePush) bool {
		return c.p.Kind == kind && c.p.ID == id && !c.p.Clear
	})
}

func (p *swiftPreview) connected(t *testing.T) {
	time.Sleep(time.Second)
	waitFor(t, "broker", func() bool { return p.fx.broker.Snapshot().Connected })
}

func (p *swiftPreview) sendAlerts() {
	p.fx.fb.send(map[string]any{"type": "alerts", "items": p.alerts, "deviceCodes": p.codes})
}

func (p *swiftPreview) setAlerts(alerts, codes []map[string]any) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.alerts, p.codes = alerts, codes
	p.sendAlerts()
}

func (p *swiftPreview) hook(f *fakeBroker, frame map[string]any) {
	p.mu.Lock()
	defer p.mu.Unlock()
	switch frame["type"] {
	case "alerts.subscribe":
		if !p.held && p.alerts != nil {
			p.sendAlerts()
		}
	case "mode.set":
		var expires any
		if frame["mode"] == "bypass" {
			expires = p.fx.clock.Now().Add(time.Hour).UnixMilli()
		}
		f.send(map[string]any{"type": "mode", "mode": frame["mode"], "expiresAt": expires})
		f.send(map[string]any{"type": "mode.result", "op": "set", "ref": frame["ref"], "ok": true, "mode": frame["mode"], "expiresAt": expires})
	case "alerts.dismiss":
		next := make([]map[string]any, 0, len(p.alerts))
		for _, a := range p.alerts {
			next = append(next, alertFrame(a["id"].(string), a["text"].(string), a["read"] == true || a["id"] == frame["id"]))
		}
		p.alerts = next
		p.sendAlerts()
		f.send(map[string]any{"type": "alerts.result", "op": "dismiss", "ref": frame["ref"], "ok": true, "id": frame["id"]})
	}
}

func (p *swiftPreview) activity() {
	session := map[string]any{"id": "norm-agent", "status": "verified", "herdrPane": "w1:p1"}
	for _, row := range []map[string]any{
		{"action": "echo row-allowed", "decision": "allow", "decisionReason": "Allowed by policy rule", "session": session},
		{"action": "echo row-denied", "decision": "denied", "decisionReason": "Denied by Nate", "session": session},
		{"action": "echo row-grant", "decision": "grant-issued", "decisionReason": "issued", "grantId": "abcd"},
		{"action": "echo row-timeout", "decision": "timeout", "decisionReason": "timed out", "session": session},
	} {
		row["timestamp"] = p.fx.clock.Now().UTC().Format("2006-01-02T15:04:05.000Z")
		line, _ := json.Marshal(row)
		p.fx.fb.send(map[string]any{"type": "activity", "line": string(line)})
	}
	p.fx.fb.send(map[string]any{"type": "activity", "line": "row-raw"})
}

func TestServeForSwift(t *testing.T) {
	addr := os.Getenv("SWIFT_PREVIEW_ADDR")
	if addr == "" {
		t.Skip("no address")
	}
	tf := newTermFixture(t)
	fx := tf.fixture
	store, err := openDeviceStore(filepath.Join(fx.dir, "devices.json"), fx.clock.Now)
	if err != nil {
		t.Fatal(err)
	}
	tf.app.devices, tf.app.approvalSrc = store, []string{"norm"}
	tf.handler = tf.app.Handler()
	tf.app.showWait, tf.app.showEvery = 2*time.Second, 50*time.Millisecond
	local := pane("w1:p1", "claude", "working")
	local.Cwd = "/home/natevick/app"
	second := pane("w1:p2", "grok", "idle")
	second.Cwd = "/srv/web"
	third := pane("w1:p3", "claude", "idle")
	third.Cwd = "/home/natevick/app"
	remote := pane("w1:p1", "claude", "blocked")
	remote.Cwd = "/home/norm/app"
	tf.src.set("", local, second, third)
	tf.src.set("norm", remote)
	p := &swiftPreview{fx: fx, tf: tf, env: slices.Clone(tf.herdr.extraEnv), sender: &fakeDeviceSender{status: 200}, nonces: map[string]bool{}}
	p.native = newDeviceNotifier(store, p.sender, fx.broker, fx.clock.Now, slog.New(slog.NewTextHandler(fx.logs, nil)))
	tf.app.devicePush = p.native
	fx.fb.setHook(p.hook)
	p.connected(t)
	p.setAlerts([]map[string]any{}, []map[string]any{})
	waitFor(t, "alerts", func() bool { return fx.broker.PushState().AlertsReady })
	p.native.PollAlerts(t.Context())
	go p.native.Run(t.Context())
	go p.keepDown()
	tick := func() { fx.clock.Advance(time.Since(fx.clock.Now())) }
	tick()
	l, err := net.Listen("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	srv := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tick()
		q := r.URL.Query()
		switch r.URL.Path {
		case "/__code":
			code, _, _ := fx.codes.Issue()
			_, _ = w.Write([]byte(code))
		case "/__add":
			id, _ := strconv.Atoi(q.Get("id"))
			extra := map[string]any{"cwd": "/home/norm/app", "credentials": []string{"GH_TOKEN"}, "root": q.Get("root") == "1",
				"session": map[string]any{"id": "norm-agent", "status": "verified", "herdrPane": "w1:p1"}}
			if a := q.Get("arg"); a != "" {
				extra["argv"] = []string{"git", "fetch", "--all", a}
				extra["action"] = "git fetch --all " + a
			}
			fx.addPending(plainAdd(fx, id, extra))
		case "/__remove":
			id, _ := strconv.Atoi(q.Get("id"))
			fx.fb.send(map[string]any{"type": "remove", "requestId": id, "id": id})
		case "/__decisions":
			for _, d := range fx.fb.decisions() {
				fmt.Fprintf(w, "%v %v\n", d["id"], d["decision"])
			}
		case "/__frames":
			for _, m := range fx.fb.framesOfType(q.Get("type")) {
				delete(m, "ref")
				delete(m, "type")
				raw, _ := json.Marshal(m)
				fmt.Fprintf(w, "%s\n", raw)
			}
		case "/__activity":
			p.listed.Do(p.activity)
		case "/__alerts":
			p.setAlerts([]map[string]any{
				alertFrame("a1", "**Deploy** failed, see https://evil.example/x and [this](https://evil.example/y)", false),
				alertFrame("a2", "second alert", false),
			}, []map[string]any{
				deviceFrame("c1", "https://my-sso.awsapps.com/start/#/device?user_code=ABCD-EFGH", "ABCD-EFGH"),
				deviceFrame("c2", "https://evil.example/device", "WXYZ-WXYZ"),
			})
			waitFor(t, "alerts", func() bool { return fx.broker.Snapshot().Alerts.Unread == 2 })
		case "/__list":
			alerts, codes := []map[string]any{}, []map[string]any{}
			for _, id := range strings.FieldsFunc(q.Get("alerts"), func(r rune) bool { return r == ',' }) {
				alerts = append(alerts, alertFrame(id, "alert "+id, slices.Contains(strings.Split(q.Get("read"), ","), id)))
			}
			for _, id := range strings.FieldsFunc(q.Get("codes"), func(r rune) bool { return r == ',' }) {
				codes = append(codes, deviceFrame(id, "https://my-sso.awsapps.com/start/#/device?user_code=ABCD-EFGH", "ABCD-EFGH"))
			}
			p.setAlerts(alerts, codes)
			waitFor(t, "alerts", func() bool { return fx.broker.Snapshot().Alerts.Total == len(alerts) })
		case "/__pushed":
			fmt.Fprint(w, p.pushed(q.Get("t"), q.Get("id")))
		case "/__acked":
			fmt.Fprint(w, p.native.Acked("nPHONE", q.Get("t"), q.Get("id")))
		case "/__settled":
			fmt.Fprint(w, fx.broker.settled())
		case "/__down":
			p.mu.Lock()
			p.held = true
			p.mu.Unlock()
			p.setDown(true)
			time.Sleep(200 * time.Millisecond)
		case "/__sessions":
			p.sessions(q)
		case "/__net":
			p.setNet(q)
		case "/__unlocks":
			p.mu.Lock()
			fmt.Fprintf(w, "%d %d %d", p.asked, len(p.nonces), p.made)
			p.mu.Unlock()
		case "/__paths":
			p.mu.Lock()
			_, _ = w.Write([]byte(strings.Join(p.paths, "\n")))
			p.mu.Unlock()
		case "/__posts":
			p.mu.Lock()
			fmt.Fprintf(w, "%d %d", p.starts, p.shows)
			p.mu.Unlock()
		case "/__argv":
			for _, args := range tf.argvs() {
				raw, _ := json.Marshal(args)
				fmt.Fprintf(w, "%s\n", raw)
			}
		case "/__up":
			p.mu.Lock()
			p.held = q.Get("hold") != ""
			p.mu.Unlock()
			p.setDown(false)
			p.connected(t)
			if id, err := strconv.Atoi(q.Get("add")); err == nil {
				fx.addPending(plainAdd(fx, id, nil))
			}
			fx.fb.send(map[string]any{"type": "mode", "mode": "normal", "expiresAt": nil})
			hold, _ := strconv.Atoi(q.Get("hold"))
			time.Sleep(time.Duration(hold) * time.Millisecond)
			p.mu.Lock()
			p.held = false
			p.sendAlerts()
			p.mu.Unlock()
		case "/__noalerts":
			p.setAlerts([]map[string]any{}, []map[string]any{})
		case "/__mode":
			fx.fb.send(map[string]any{"type": "mode", "mode": q.Get("mode"), "expiresAt": nil})
			waitFor(t, "mode", func() bool { return fx.broker.Mode() == q.Get("mode") })
		case "/__version":
			_, _ = w.Write([]byte(buildVersion()))
		case "/__fp":
			id, _ := strconv.Atoi(q.Get("id"))
			_, _ = w.Write([]byte(fx.fp(id)))
		case "/__wantpush":
			p.mu.Lock()
			p.push = q.Get("id") + " " + q.Get("fp")
			p.mu.Unlock()
		case "/__wantraw":
			p.mu.Lock()
			p.push = "raw " + q.Get("body")
			p.mu.Unlock()
		case "/__takepush":
			p.mu.Lock()
			_, _ = w.Write([]byte(p.push))
			p.push = ""
			p.mu.Unlock()
		case "/__logs":
			_, _ = w.Write([]byte(fx.logs.String()))
		case "/__now":
			fmt.Fprintf(w, "%d", fx.clock.Now().UnixMilli())
		case "/__device":
			if list := fx.app.devices.List(); len(list) == 1 {
				_, _ = w.Write([]byte(list[0].ID))
			}
		case "/__revoke":
			for _, d := range fx.app.devices.List() {
				if _, err := fx.app.devices.Revoke(d.ID); err != nil {
					http.Error(w, err.Error(), http.StatusInternalServerError)
					return
				}
			}
		case "/__lock":
			for _, d := range fx.app.devices.List() {
				fx.sessions.RevokeCredential(deviceCred(d.ID))
			}
		default:
			p.posted(r.URL.Path)
			r.RemoteAddr = phoneAddr
			r.Host = testFQDN
			p.serve(w, r)
		}
	})}
	go func() { _ = srv.Serve(l) }()
	time.Sleep(55 * time.Minute)
}
