(* gen_bit.ml -- minimal SAMPLE->(wait)->RXLD->OUTPUT receive-value primitive, thread3 pin5.
   KEY timing fact on the real chip: SAMPLE schedules its capture `cap_lead` ticks AHEAD as
   an appointment; the sequencer does NOT block, so RXLD (next in program order) must not run
   until tb has passed the capture. We use a small cap_lead and burn time with SET gaps so the
   capture has landed in rxu[3]'s FIFO before RXLD pops it. Then OUTPUT drives uo_out[5] =
   captured bit and pin6 rises as a DONE marker. *)
open Isa
let p_dat=5 and p_clk=6 and own3=0x00E0 and cap_lead=2 and settle=20
let () =
  let dir = if Array.length Sys.argv>1 then Sys.argv.(1) else "." in
  let prog = [|
    load cap_lead;                       (* small sample delay *)
    sample ~mask:own3 ();                (* capture pin5 level ~cap_lead ticks ahead *)
    set ~delay:settle ~pin:p_clk Low;    (* GAP1: burn time so the capture appointment fires *)
    set ~delay:settle ~pin:p_clk Low;    (* GAP2: ... before RXLD pops *)
    rxld ();                             (* now the FIFO has the capture; shifter <- it *)
    set ~delay:settle ~pin:p_clk Low;    (* settle: shifter write lands before OUTPUT *)
    setm ~mask:(1 lsl p_dat) ~mode:Drive ();   (* uo_out[5] <- shifter[5] = captured bit *)
    set ~delay:settle ~pin:p_clk High;   (* DONE marker *)
    setc ~counter:0 1; brnz ~counter:0 ~target:8 (* park *)
  |] in
  let oc=open_out (Filename.concat dir "bit_t3.hex") in
  Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog; close_out oc;
  Printf.printf "bit_t3.hex: %d words\n" (Array.length prog)
