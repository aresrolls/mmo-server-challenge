namespace game;
import worker;

fn extension(c: worker::Ctx, slot: i64, opcode: u8, payload: const u8[:]) -> bool { true }

fn tick(c: worker::Ctx) {}

fn publish(c: worker::Ctx, events: u8[:]) -> i64 { 0 }

fn receive(c: worker::Ctx, events: const u8[:]) {}
