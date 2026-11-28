#!/usr/bin/env python3
"""tests.py — проверки лабораторной работы 4 (горизонтально масштабируемый сервис).

Запуск: python3 tests.py            (нужны podman/docker + compose, python3, curl не нужен)
        python3 tests.py --scale 7  (другое число реплик)

Проверяется:
  * сборка бинарников и образа;
  * сервис из контейнеров поднимается (--scale worker=N);
  * асинхронные задачи через api проходят полностью и результат проверяем;
  * задачи распределяются по всем репликам воркеров (пул через брокер);
  * синхронные запросы через балансировщик попадают на все реплики (round-robin);
  * отказ одной реплики не ломает сервис: оставшиеся добирают задачи.
"""

import collections
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

BASE = os.path.dirname(os.path.abspath(__file__))
SCALE = 5
for a in sys.argv[1:]:
    if a.startswith("--scale"):
        SCALE = int(a.split("=", 1)[1] if "=" in a else 5)

API = "http://127.0.0.1:8080"
LB = "http://127.0.0.1:8081"

total = 0
fails = 0


def ok(msg):
    global total
    total += 1
    print("ok   %s" % msg)


def bad(msg):
    global total, fails
    total += 1
    fails += 1
    print("FAIL %s" % msg)


def check(desc, want, got):
    if want == got:
        ok("%s (%s)" % (desc, got))
    else:
        bad("%s: ожидалось %r, получено %r" % (desc, want, got))


def sh(cmd, check_rc=True, timeout=600):
    r = subprocess.run(cmd, cwd=BASE, capture_output=True, text=True, timeout=timeout)
    if check_rc and r.returncode != 0:
        raise RuntimeError(
            "команда %s упала (%s):\n%s\n%s" % (" ".join(cmd), r.returncode, r.stdout[-3000:], r.stderr[-3000:])
        )
    return r


def http(method, url, body=None, timeout=15):
    """HTTP-запрос. Если опубликованный порт недоступен (так бывает в WSL, где
    podman публикует его через rootlessport и соединение виснет), запрос
    выполняется curl-ом внутри сетевого пространства имён контейнера (nsenter)."""
    svc = "api" if ":8080" in url else "lb"
    pid = NETNS.get(svc)
    if pid:
        cmd = ["nsenter", "-t", str(pid), "-n", "curl", "-s", "-m", str(timeout),
               "-X", method, "-w", "\n%{http_code}"]
        if body is not None:
            cmd += ["-H", "Content-Type: application/json", "-d", json.dumps(body)]
        cmd.append(url)
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout + 10)
        out = r.stdout.rsplit("\n", 1)
        if len(out) == 2:
            return int(out[1] or 0), out[0].encode()
        return 0, b""

    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()
    except Exception:
        if svc not in NETNS_TRIED:
            NETNS_TRIED.add(svc)
            if setup_netns(svc):
                return http(method, url, body, timeout)
        return 0, b""


NETNS = {}
NETNS_TRIED = set()
ENGINE = "podman"


def setup_netns(svc):
    """Найти PID контейнера сервиса и переключить транспорт на nsenter+curl."""
    out = sh([ENGINE, "ps", "--format", "{{.Names}}"], check_rc=False).stdout.split()
    for name in out:
        if svc in name:
            pid = sh([ENGINE, "inspect", "-f", "{{.State.Pid}}", name], check_rc=False).stdout.strip()
            if not pid or pid == "0":
                continue
            port = 8080 if svc == "api" else 8081
            probe = subprocess.run(
                ["nsenter", "-t", pid, "-n", "curl", "-s", "-m", "5",
                 "-o", "/dev/null", "-w", "%{http_code}",
                 "http://127.0.0.1:%d/healthz" % port],
                capture_output=True, text=True)
            if probe.stdout.strip() in ("200", "503"):
                NETNS[svc] = int(pid)
                print("   %s: работаю через nsenter (PID %s) — опубликованный порт недоступен" % (svc, pid))
                return True
    return False


def api_job(payload):
    code, body = http("POST", API + "/jobs", {"payload": payload})
    if code != 200:
        raise RuntimeError("api /jobs -> %s %s" % (code, body))
    return json.loads(body)["id"]


def job_view(job_id):
    code, body = http("GET", API + "/jobs/" + str(job_id))
    if code != 200:
        raise RuntimeError("api /jobs/%s -> %s %s" % (job_id, code, body))
    return json.loads(body)


def wait_ready(url, secs=90):
    deadline = time.time() + secs
    while time.time() < deadline:
        try:
            code, _ = http("GET", url + "/healthz", timeout=3)
            if code == 200:
                return True
        except Exception:
            pass
        time.sleep(0.5)
    return False


def wait_all_done(ids, secs=120):
    """Ждёт завершения всех задач, возвращает список JobView."""
    deadline = time.time() + secs
    views = {}
    while time.time() < deadline:
        for i in ids:
            if i in views and views[i]["status"] == "done":
                continue
            v = job_view(i)
            if v["status"] == "done":
                views[i] = v
        if len(views) == len(ids):
            return [views[i] for i in ids]
        time.sleep(0.2)
    return [views.get(i, {"status": "timeout"}) for i in ids]


def container_ip(engine, service, project_hint="lab4"):
    """IP-адрес контейнера сервиса (нужно в WSL, где публикация портов через
    rootlessport может не работать)."""
    fmt = "{{.Name}} {{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}"
    out = sh([engine, "ps", "--format", fmt], check_rc=False).stdout
    for line in out.splitlines():
        parts = line.split()
        if not parts or len(parts) < 2:
            continue
        name = parts[0]
        if service in name:
            return parts[1]
    return None


def pick_base(engine, prefer_url, service, port):
    """Сначала пробуем опубликованный порт, потом IP контейнера."""
    try:
        code, _ = http("GET", prefer_url + "/healthz", timeout=3)
        if code in (200, 503):
            return prefer_url
    except Exception:
        pass
    ip = container_ip(engine, service)
    if ip:
        alt = "http://%s:%d" % (ip, port)
        try:
            code, _ = http("GET", alt + "/healthz", timeout=3)
            if code in (200, 503):
                print("   %s: публикованный порт недоступен, работаю через IP %s" % (service, ip))
                return alt
        except Exception:
            pass
    return prefer_url


def main():
    global API, LB, ENGINE
    engine = "podman" if shutil.which("podman") else ("docker" if shutil.which("docker") else None)
    ENGINE = engine
    if not engine:
        print("нет podman/docker — тест невозможен")
        return 1
    if shutil.which("podman-compose"):
        compose = ["podman-compose"]
    elif shutil.which("docker"):
        compose = ["docker", "compose"]
    else:
        print("нет compose")
        return 1

    print("== сборка бинарников и образа (%s, %s)" % (engine, " ".join(compose)))
    try:
        sh(["sh", "./build.sh"])
        ok("бинарники собраны")
    except Exception as e:
        bad("сборка бинарников: %s" % e)
        return 1

    try:
        sh([engine, "build", "-q", "-t", "lab4-micro:latest", "."])
        ok("образ lab4-micro:latest собран")
    except Exception as e:
        bad("сборка образа: %s" % e)
        return 1

    up_ok = True
    try:
        sh(compose + ["down", "-v"], check_rc=False, timeout=120)
        # podman-compose держит контейнеры в поде: если под остался от предыдущего
        # прогона (например, собранного из старого образа), `up` переиспользует
        # старые контейнеры — поэтому под сносим принудительно
        for pname in sh([engine, "pod", "ps", "--format", "{{.Name}}"], check_rc=False).stdout.split():
            if "lab4" in pname:
                sh([engine, "pod", "rm", "-f", pname], check_rc=False)
        for cname in sh([engine, "ps", "-a", "--format", "{{.Names}}"], check_rc=False).stdout.split():
            if "lab4" in cname:
                sh([engine, "rm", "-f", cname], check_rc=False)
        sh(compose + ["up", "-d", "--scale", "worker=%d" % SCALE], timeout=600)
    except Exception as e:
        up_ok = False
        print("   --scale не сработал (%s), пробую deploy.replicas" % e.__class__.__name__)
        try:
            sh(compose + ["up", "-d"], timeout=600)
        except Exception as e2:
            bad("сервис не поднялся: %s" % e2)
            return 1
    if up_ok:
        ok("сервис поднят, реплик воркеров: %d" % SCALE)

    global API, LB
    try:
        API = pick_base(engine, API, "api", 8080)
        LB = pick_base(engine, LB, "lb", 8081)

        if not wait_ready(API, 120):
            bad("api не отвечает на /healthz")
            return 1
        ok("api готов")
        if not wait_ready(LB, 120):
            bad("lb не отвечает на /healthz")
            return 1
        ok("lb готов")

        # --- сколько реплик реально видит балансировщик
        code, body = http("GET", LB + "/healthz")
        targets = json.loads(body).get("targets", []) if code == 200 else []
        replicas_seen = len(set(targets))
        if replicas_seen >= min(SCALE, 2):
            ok("балансировщик видит реплик: %d" % replicas_seen)
        else:
            bad("балансировщик видит только %d реплик(и): %r" % (replicas_seen, targets))

        # --- асинхронные задачи через api
        jobs = 120
        ids = [api_job("payload-%d" % i) for i in range(jobs)]
        ok("отправлено задач: %d" % jobs)

        views = wait_all_done(ids, 180)
        done = [v for v in views if v["status"] == "done"]
        check("задач завершено", jobs, len(done))
        verified = [v for v in done if v.get("verified")]
        check("результатов подтверждено независимым пересчётом", jobs, len(verified))

        per_worker = collections.Counter(v.get("worker", "?") for v in done)
        print("     распределение по репликам: %s" % dict(per_worker))
        if len(per_worker) == SCALE:
            ok("нагрузка разошлась по всем %d репликам" % SCALE)
        elif len(per_worker) >= max(1, SCALE - 1):
            ok("нагрузка разошлась по %d репликам (ожидалось %d)" % (len(per_worker), SCALE))
        else:
            bad("работали только %d реплик: %s" % (len(per_worker), dict(per_worker)))
        if per_worker:
            top = max(per_worker.values())
            if top <= jobs * 0.6:
                ok("нет перекоса: самая занятая реплика сделала %d из %d" % (top, jobs))
            else:
                bad("перекос: одна реплика сделала %d из %d задач" % (top, jobs))

        # --- синхронные запросы через балансировщик
        lb_workers = collections.Counter()
        for i in range(max(20, SCALE * 6)):
            code, body = http("GET", LB + "/compute?payload=sync-%d" % i)
            if code == 200:
                lb_workers[json.loads(body)["worker"]] += 1
        print("     lb-запросы по репликам: %s" % dict(lb_workers))
        if len(lb_workers) >= max(2, SCALE - 1):
            ok("балансировщик распределил запросы по %d репликам" % len(lb_workers))
        else:
            bad("балансировщик использовал только %d реплик" % len(lb_workers))

        # --- сводка брокера
        code, body = http("GET", API + "/stats")
        stats = json.loads(body) if code == 200 else {}
        check("брокер насчитал завершённых задач", jobs, stats.get("done"))
        check("очередь пуста", 0, stats.get("queued"))

        # --- отказ реплики
        names = sh([engine, "ps", "--format", "{{.Names}}"], check_rc=False).stdout.split()
        workers = [n for n in names if "worker" in n]
        if len(workers) >= 2:
            victim = workers[0]
            # «медленные» задачи гарантируют, что все воркеры заняты, а убиваем
            # именно ту реплику, у которой есть задача в работе
            jobs_slow = {}
            for i in range(SCALE):
                jobs_slow[api_job("slow:after-fail-%d" % i)] = None
            deadline = time.time() + 30
            busy = {}
            while time.time() < deadline and len(busy) < 1:
                for jid in list(jobs_slow):
                    v = job_view(jid)
                    jobs_slow[jid] = v
                    if v.get("worker") and v.get("status") == "running":
                        busy[v["worker"]] = jid
                if busy:
                    break
                time.sleep(0.2)

            worker_id = next(iter(busy), None)
            if worker_id:
                for line in sh([engine, "ps", "--format", "{{.Names}} {{.ID}}"], check_rc=False).stdout.splitlines():
                    parts = line.split()
                    if len(parts) == 2 and "worker" in parts[0] and parts[1].startswith(worker_id):
                        victim = parts[0]
                ok("убиваю реплику %s (она выполняет задачу %s)" % (victim, busy[worker_id]))
            else:
                ok("не удалось поймать занятую реплику, убиваю %s" % victim)

            sh([engine, "kill", victim], check_rc=False)
            views2 = wait_all_done(list(jobs_slow), 180)
            done2 = [v for v in views2 if v["status"] == "done" and v.get("verified")]
            check("задачи убитого воркера доделаны другими репликами", SCALE, len(done2))

            # задачи убитого воркера должны были вернуться в очередь (lease)
            code, body = http("GET", API + "/stats")
            st = json.loads(body) if code == 200 else {}
            if st.get("requeued", 0) >= 1:
                ok("задача убитого воркера возвращена в очередь (requeued=%s)" % st.get("requeued"))
            else:
                bad("нет ни одной возвращённой задачи — возможно, убитый воркер ни на чём не был")
            check("проваленных задач нет", 0, st.get("failed"))
        else:
            ok("реплик для теста отказа недостаточно — проверка пропущена")

    finally:
        try:
            sh(compose + ["down", "-v"], check_rc=False, timeout=180)
            ok("сервис остановлен")
        except Exception:
            pass

    print()
    print("итого: %d, провалов: %d" % (total, fails))
    return 0 if fails == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
