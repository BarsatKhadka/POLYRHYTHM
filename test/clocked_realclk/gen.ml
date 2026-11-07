(* clocked_realclk/gen.ml -- real-clock clocked-protocol emit on thread 0: DATA on pin0,
   a real SCK on pin1 (thread 0 owns pins 0,1 on the bm transceiver). Per bit: drive data,
   raise clock (sample edge), lower clock -- all via timed SET appointments, so the clock
   edges land at time-base times, UNAFFECTED by the 3-phase fetch rate. sigrok spi decodes
   with the chip's OWN clock (no reconstruction), robust under any fetch. Covers the clocked
   families: clk_byte/APA102/SPI (rc8 = 8-bit msb), nibble (rcn = 4-bit msb), JTAG-TDI
   (rcj = 8-bit lsb-first).  usage: gen <dir> *)
open Isa
let dat = 0 and clk = 1 and d = 4
let lvl b = if b land 1 = 1 then High else Low
let hexout dir name prog =
  let oc = open_out (Filename.concat dir (name ^ ".hex")) in
  Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog; close_out oc
(* emit [nb] bits of [value]; [msb] chooses bit order (msb-first vs lsb-first) *)
let emit ~msb nb value =
  let p = ref [] in let add i = p := i :: !p in
  let order = if msb then List.init nb (fun k -> nb-1-k) else List.init nb (fun k -> k) in
  List.iter (fun k ->
    add (set ~delay:d ~pin:dat (lvl (value lsr k)));
    add (set ~delay:d ~pin:clk High);
    add (set ~delay:d ~pin:clk Low)) order;
  let s = List.length !p in add (setc ~counter:0 1); add (brnz ~counter:0 ~target:s);
  Array.of_list (List.rev !p)
let () =
  let dir = Sys.argv.(1) in
  List.iter (fun v -> hexout dir (Printf.sprintf "rc8_%02x"  v) (emit ~msb:true  8 v)) [0;0xff;0x55;0xaa;0x53;0xc3;0x80;1];
  List.iter (fun v -> hexout dir (Printf.sprintf "rcn_%x"    v) (emit ~msb:true  4 v)) [0;0xf;0x5;0xa;0x9];
  List.iter (fun v -> hexout dir (Printf.sprintf "rcj_%02x"  v) (emit ~msb:false 8 v)) [0;0xff;0x55;0xaa;0x53;0xc3;0x80;1];
  Printf.printf "real-clock emit: rc8(8-bit msb) rcn(4-bit msb nibble) rcj(8-bit lsb jtag) -> %s\n" dir
