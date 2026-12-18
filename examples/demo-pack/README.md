# Demo pack (fictional data)

Acme Robotics, a fictional company. People: Maya Chen, Alex Romero, Jon Park, Sam Iyer. You are "Jordan".
Use it to try Wingman, take screenshots, or develop without connecting real accounts.

```bash
python3 examples/demo-pack/make_demo_store.py          # builds ~/.wingman-demo and profile.json
.venv/bin/python wingmand/ask_service.py --profile examples/demo-pack/profile.json --port 8799
WINGMAN_PORT=8799 app/WingmanPanel/.build/release/WingmanPanel --demo-tour
```
