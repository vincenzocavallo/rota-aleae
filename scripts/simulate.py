"""Model uniform slots independently of the local operator-controlled mock."""
from random import Random

# Amounts in milli-ETH, with one entry per slot in RotaWheel.outcome.
slots = [0] * 570 + [200] * 425 + [500] * 4 + [1000] * 1
ticket = 100
fee = 10
rng = Random(42)
pool = 0
owed = 0
paid = 0
spins = 10000
for _ in range(spins):
    pool += ticket - fee
    owed += rng.choice(slots)
    payment = min(pool, owed)  # One player claims after every spin.
    pool -= payment
    owed -= payment
    paid += payment

print(f"Uniform theoretical RTP: {sum(slots) / (len(slots) * ticket):.2%}")
print(f"{spins} spins, credited RTP: {(paid + owed) / (spins * ticket):.2%}")
print(f"Paid: {paid / 1000} ETH, outstanding: {owed / 1000} ETH, pool: {pool / 1000} ETH")
