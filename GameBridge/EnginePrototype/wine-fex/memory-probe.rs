//! Isolated CPU/memory prerequisite. No PE loader, Windows APIs, Steam or graphics.
//! Exercises the WIE CPU; raw bytes below are real x86-64 instructions.
use std::{hint::black_box, sync::{Arc, Barrier}, time::Instant};
use wie_cpu::{CpuEngine, JitCpu, MEM_COMMIT, MEM_RESERVE, protect};

const CODE: u64 = 0x1_4000_0000;
const STACK: u64 = 0x2_0000_0000;
const LOW: u64 = 0x7ffe_0000;
const STOP: u64 = 0x7000_0000;
const LOAD: &[u8] = &[0x48, 0x8b, 0x01, 0xc3]; // mov rax,[rcx]; ret
const ABSOLUTE_LOAD: &[u8] = &[
    0x48, 0xb8, 0, 0, 0xfe, 0x7f, 0, 0, 0, 0, // movabs rax,0x7ffe0000
    0x48, 0x8b, 0x00, 0xc3, // mov rax,[rax]; ret
];
const STORE: &[u8] = &[0x48, 0x89, 0x11, 0xc3]; // mov [rcx],rdx; ret
const VECTOR: &[u8] = &[
    0xf3, 0x0f, 0x6f, 0x01, // movdqu xmm0,[rcx]
    0xf3, 0x0f, 0x7f, 0x02, // movdqu [rdx],xmm0
    0xc3,
];
const COUNTER: &[u8] = &[
    0x48, 0x8b, 0x01, // loop: mov rax,[rcx]
    0x48, 0xff, 0xc0, // inc rax
    0x48, 0x89, 0x01, // mov [rcx],rax
    0xff, 0xca,       // dec edx
    0x75, 0xf3,       // jnz loop
    0xc3,
];
const ATOMIC: &[u8] = &[
    0xb8, 1, 0, 0, 0, // loop: mov eax,1
    0xf0, 0x48, 0x0f, 0xc1, 0x01, // lock xadd [rcx],rax
    0xff, 0xca, // dec edx
    0x75, 0xf2, // jnz loop
    0xc3,
];

fn setup(code: &[u8]) -> JitCpu {
    let mut cpu = JitCpu::open_x86_64();
    for (base, protection) in [(CODE, protect::PAGE_EXECUTE_READWRITE),
        (STACK, protect::PAGE_READWRITE), (LOW, protect::PAGE_READWRITE)] {
        assert_eq!(cpu.virtual_alloc(base, 0x4000, MEM_RESERVE | MEM_COMMIT, protection).unwrap(), base);
    }
    cpu.mem_write(CODE, code).unwrap();
    cpu.virtual_protect(CODE, 0x4000, protect::PAGE_EXECUTE_READ).unwrap();
    cpu.install_runtime_hooks(STOP, STOP + 1, vec![1_u8, 0].into()).unwrap();
    cpu.precompile_at(CODE);
    cpu
}

fn run(cpu: &mut JitCpu, address: u64, argument: u64, budget: usize) -> wie_cpu::RunUntilHook {
    cpu.write_rsp(STACK + 0x3000).unwrap();
    cpu.mem_write(STACK + 0x3000, &STOP.to_le_bytes()).unwrap();
    cpu.write_rcx(address).unwrap();
    cpu.write_rdx(argument).unwrap();
    cpu.run_until_stop(CODE, STOP, 0, budget, STOP, STOP + 1).unwrap()
}

fn finished(cpu: &mut JitCpu, result: wie_cpu::RunUntilHook) {
    assert!(!result.invalid_memory.hit, "unexpected fault: {:?}", result.invalid_memory);
    assert_eq!(cpu.read_rip().unwrap(), STOP, "instruction budget exhausted");
    assert!(cpu.cpu_stats().unwrap().jit_insns > 0, "no translated ARM64 instructions executed");
    assert_eq!(cpu.cpu_stats().unwrap().iced_insns, 0, "tested sequence fell back to interpreter");
}

fn value(cpu: &mut JitCpu, address: u64) -> u64 {
    let mut bytes = [0_u8; 8];
    cpu.mem_read(address, &mut bytes).unwrap();
    u64::from_le_bytes(bytes)
}

fn fault(cpu: &mut JitCpu, result: wie_cpu::RunUntilHook, address: u64, size: i32, write: bool, ip: u64) {
    let f = result.invalid_memory;
    assert!(f.hit, "missing guest access violation");
    assert_eq!(f.exception_code, wie_cpu::exception_code::ACCESS_VIOLATION);
    assert_eq!(f.address, address, "wrong denied guest subaccess: {f:?}");
    assert_eq!(f.size, size);
    assert_eq!(f.access_type, i32::from(write));
    assert_eq!(cpu.read_rip().unwrap(), ip, "fault advanced beyond the instruction");
    assert_eq!(cpu.cpu_stats().unwrap().iced_insns, 0);
    println!("DETAIL fault={f:?} stats={:?}", cpu.cpu_stats().unwrap());
}

fn low_address() {
    let mut cpu = setup(ABSOLUTE_LOAD);
    let expected = 0x1122_3344_5566_7788_u64;
    cpu.mem_write(LOW, &expected.to_le_bytes()).unwrap();
    let host = cpu.host_span(LOW, 8, false).unwrap() as usize;
    assert!(host >= 0x1_0000_0000 && host as u64 != LOW);
    cpu.virtual_protect(LOW, 0x1000, protect::PAGE_READONLY).unwrap();
    let result = run(&mut cpu, LOW, 0, 1000);
    finished(&mut cpu, result);
    assert_eq!(cpu.read_rax().unwrap(), expected);
    println!("DETAIL low_address guest={LOW:#x} host={host:#x} stats={:?}", cpu.cpu_stats().unwrap());
}

fn protection_change() {
    let mut cpu = setup(STORE);
    // Warm the same translated block/page lookup before removing write access.
    let result = run(&mut cpu, LOW + 0x1000, 41, 1000);
    finished(&mut cpu, result);
    let generation = cpu.mem_generation();
    cpu.virtual_protect(LOW + 0x1000, 0x1000, protect::PAGE_READONLY).unwrap();
    assert!(cpu.mem_generation() > generation);
    let result = run(&mut cpu, LOW + 0x1000, 99, 1000);
    fault(&mut cpu, result, LOW + 0x1000, 8, true, CODE);
    assert_eq!(value(&mut cpu, LOW + 0x1000), 41);
    let result = run(&mut cpu, LOW, 53, 1000);
    finished(&mut cpu, result);
    assert_eq!(value(&mut cpu, LOW), 53, "adjacent 4KB page must remain writable");
    cpu.virtual_protect(LOW + 0x1000, 0x1000, protect::PAGE_READWRITE).unwrap();
    let result = run(&mut cpu, LOW + 0x1000, 61, 1000);
    finished(&mut cpu, result);
    assert_eq!(value(&mut cpu, LOW + 0x1000), 61);
}

fn scalar_cross_page() {
    let mut cpu = setup(LOAD);
    let address = LOW + 0xffc;
    let expected = 0xabcd_1234_5678_9876_u64;
    cpu.mem_write(address, &expected.to_le_bytes()).unwrap();
    let result = run(&mut cpu, address, 0, 1000);
    finished(&mut cpu, result);
    assert_eq!(cpu.read_rax().unwrap(), expected);
    cpu.virtual_protect(LOW + 0x1000, 0x1000, protect::PAGE_NOACCESS).unwrap();
    cpu.write_rax(0xdead_beef_1234_5678).unwrap();
    let result = run(&mut cpu, address, 0, 1000);
    fault(&mut cpu, result, address, 8, false, CODE);
    assert_eq!(cpu.read_rax().unwrap(), 0xdead_beef_1234_5678, "faulting load modified RAX");
}

fn vector_cross_page() {
    let mut cpu = setup(VECTOR);
    let input: Vec<u8> = (0..16).map(|x| x * 13).collect();
    let address = LOW + 0xff8;
    let destination = LOW + 0x2000;
    cpu.mem_write(address, &input).unwrap();
    let result = run(&mut cpu, address, destination, 1000);
    finished(&mut cpu, result);
    let mut output = [0_u8; 16];
    cpu.mem_read(destination, &mut output).unwrap();
    assert_eq!(output.as_slice(), input.as_slice());
    cpu.virtual_protect(LOW + 0x1000, 0x1000, protect::PAGE_NOACCESS).unwrap();
    cpu.mem_write(destination, &[0xa5; 16]).unwrap();
    let mut context = cpu.snapshot_thread_context();
    context.xmm[0] = u128::MAX;
    cpu.restore_thread_context(&context);
    let result = run(&mut cpu, address, destination, 1000);
    // WIE currently reports the failing 8-byte half of a split MOVDQU.
    fault(&mut cpu, result, LOW + 0x1000, 8, false, CODE);
    cpu.mem_read(destination, &mut output).unwrap();
    assert_eq!(output, [0xa5; 16], "execution continued to destination store after fault");
    assert_eq!(cpu.snapshot_thread_context().xmm[0], u128::MAX, "faulting load modified XMM0");
}

fn scalar_cross_page_store() {
    let mut cpu = setup(STORE);
    let address = LOW + 0xffc;
    cpu.mem_write(address, &[0xa5; 8]).unwrap();
    cpu.virtual_protect(LOW + 0x1000, 0x1000, protect::PAGE_READONLY).unwrap();
    let result = run(&mut cpu, address, 0x1234_5678_90ab_cdef, 1000);
    fault(&mut cpu, result, address, 8, true, CODE);
    let mut output = [0_u8; 8];
    cpu.mem_read(address, &mut output).unwrap();
    assert_eq!(output, [0xa5; 8], "faulting scalar store partially committed");
}

fn vector_cross_page_store() {
    let mut cpu = setup(VECTOR);
    let destination = LOW + 0xff8;
    cpu.mem_write(LOW + 0x2000, &[0x5a; 16]).unwrap();
    cpu.mem_write(destination, &[0xa5; 16]).unwrap();
    cpu.virtual_protect(LOW + 0x1000, 0x1000, protect::PAGE_READONLY).unwrap();
    let result = run(&mut cpu, LOW + 0x2000, destination, 1000);
    fault(&mut cpu, result, destination, 16, true, CODE + 4);
    let mut output = [0_u8; 16];
    cpu.mem_read(destination, &mut output).unwrap();
    assert_eq!(output, [0xa5; 16], "faulting vector store partially committed");
}

fn native_buffer_roundtrip() {
    let mut cpu = setup(LOAD);
    cpu.mem_write(LOW, &0x3344_5566_7788_9900_u64.to_le_bytes()).unwrap();
    let mut fds = [-1_i32; 2];
    // A real POSIX pipe takes a translated HOST pointer, never the guest VA.
    unsafe { assert_eq!(libc::pipe(fds.as_mut_ptr()), 0); }
    let source = cpu.host_span(LOW, 8, false).unwrap();
    let destination = cpu.host_span(LOW + 0x2000, 8, true).unwrap();
    let (written, read) = unsafe {
        let w = libc::write(fds[1], source.cast(), 8);
        let r = if w == 8 { libc::read(fds[0], destination.cast(), 8) } else { -1 };
        libc::close(fds[0]);
        libc::close(fds[1]);
        (w, r)
    };
    assert_eq!((written, read), (8, 8));
    let result = run(&mut cpu, LOW + 0x2000, 0, 1000);
    finished(&mut cpu, result);
    assert_eq!(cpu.read_rax().unwrap(), 0x3344_5566_7788_9900);
    cpu.virtual_protect(LOW, 0x1000, protect::PAGE_READONLY).unwrap();
    assert!(cpu.host_span(LOW, 8, true).is_none());
    cpu.virtual_protect(LOW + 0x1000, 0x1000, protect::PAGE_NOACCESS).unwrap();
    assert!(cpu.host_span(LOW + 0xffc, 8, false).is_none());
    // This proves a flat-buffer bridge only, not arbitrary Wine pointer marshalling.
}

fn atomic_threads() {
    let mut cpu = setup(ATOMIC);
    let shared = cpu.shared_jit().clone();
    let barrier = Arc::new(Barrier::new(3));
    let mut threads = Vec::new();
    for index in 0..2 {
        let mut worker = JitCpu::new_shared(shared.clone());
        worker.install_runtime_hooks(STOP, STOP + 1, vec![1_u8, 0].into()).unwrap();
        // Distinct guest stacks; shared target data and compiled code.
        let stack = STACK + 0x1000 + index * 0x100;
        let barrier = barrier.clone();
        threads.push(std::thread::spawn(move || {
            worker.mem_write(stack, &STOP.to_le_bytes()).unwrap();
            worker.write_rsp(stack).unwrap();
            worker.write_rcx(LOW).unwrap();
            for _ in 0..4 {
                worker.write_rsp(stack).unwrap();
                worker.write_rdx(50_000).unwrap();
                barrier.wait();
                let result = worker.run_until_stop(CODE, STOP, 0, 400_000, STOP, STOP + 1).unwrap();
                finished(&mut worker, result);
                barrier.wait();
            }
            worker.cpu_stats().unwrap()
        }));
    }
    for _ in 0..4 { barrier.wait(); barrier.wait(); }
    for handle in threads { println!("DETAIL atomic_worker {:?}", handle.join().unwrap()); }
    assert_eq!(value(&mut cpu, LOW), 400_000, "lost shared atomic updates");
}

fn atomic_widths_and_faults() {
    let forms: &[(usize, &[u8])] = &[
        (1, &[0xf0, 0x0f, 0xc0, 0x01, 0xc3]),
        (2, &[0x66, 0xf0, 0x0f, 0xc1, 0x01, 0xc3]),
        (4, &[0xf0, 0x0f, 0xc1, 0x01, 0xc3]),
        (8, &[0xf0, 0x48, 0x0f, 0xc1, 0x01, 0xc3]),
    ];
    // Architectural constants: CF/PF/AF/ZF/SF/OF, independent of WIE's flag helpers.
    const MASK: u64 = 0x8d5;
    for &(width, code) in forms {
        let mask = u64::MAX >> (64 - width * 8);
        let mut observed_code = code[..code.len() - 1].to_vec();
        // Read flags in guest code so flag-liveness elimination cannot remove them.
        observed_code.extend_from_slice(&[0x9c, 0x5a, 0xc3]); // pushfq; pop rdx; ret
        let mut cpu = setup(&observed_code);
        for address in [LOW, LOW + 3, LOW + 0x1000 - (width / 2).max(1) as u64] {
            let overflow_flags = if width == 1 { 0x890 } else { 0x894 };
            for (old, expected_flags) in [(mask, 0x55_u64), (mask >> 1, overflow_flags)] {
                cpu.mem_write(address, &old.to_le_bytes()[..width]).unwrap();
                let source = 0xabcdef1200000001_u64;
                // For 64-bit form the addend itself must be 1.
                let source = if width == 8 { 1 } else { source };
                cpu.write_rax(source).unwrap();
                let result = run(&mut cpu, address, 0, 1000);
                finished(&mut cpu, result);
                let mut output = [0; 8];
                cpu.mem_read(address, &mut output[..width]).unwrap();
                assert_eq!(u64::from_le_bytes(output), old.wrapping_add(1) & mask);
                let expected_reg = if width < 4 { (source & !mask) | old } else { old };
                assert_eq!(cpu.read_rax().unwrap(), expected_reg, "source register width {width}");
                let flags = cpu.read_rdx().unwrap() & MASK;
                assert_eq!(flags, expected_flags, "flags width={width} address={address:#x}");
            }
        }
        let address = LOW + 0x1000;
        cpu.mem_write(address, &[0xa5; 8][..width]).unwrap();
        cpu.virtual_protect(address, 0x1000, protect::PAGE_READONLY).unwrap();
        cpu.write_rax(1).unwrap();
        let old_flags = cpu.snapshot_thread_context().rflags;
        let result = run(&mut cpu, address, 0, 1000);
        fault(&mut cpu, result, address, width as i32, true, CODE);
        assert_eq!(cpu.read_rax().unwrap(), 1, "faulting XADD changed source register");
        assert_eq!(cpu.snapshot_thread_context().rflags, old_flags, "faulting XADD changed flags");
        let mut output = [0; 8];
        cpu.mem_read(address, &mut output[..width]).unwrap();
        assert_eq!(&output[..width], &[0xa5; 8][..width]);
        let mut raw = setup(code);
        raw.mem_write(LOW, &mask.to_le_bytes()[..width]).unwrap();
        raw.write_rax(1).unwrap();
        let result = run(&mut raw, LOW, 0, 1000);
        finished(&mut raw, result);
        assert_eq!(u64::from(raw.snapshot_thread_context().rflags) & MASK, 0x55,
            "XADD flags lost at block exit for width {width}");
    }
}

fn benchmark() {
    let mut cpu = setup(COUNTER);
    let iterations = 200_000_u64;
    let mut native = 0_u64;
    let result = run(&mut cpu, LOW, iterations, iterations as usize * 8 + 100);
    finished(&mut cpu, result); // untimed JIT/dispatch warmup
    for sample in 0..4 {
        cpu.mem_write(LOW, &0_u64.to_le_bytes()).unwrap();
        let start = Instant::now();
        let result = run(&mut cpu, LOW, iterations, iterations as usize * 8 + 100);
        let guest_ns = start.elapsed().as_nanos();
        finished(&mut cpu, result);
        assert_eq!(value(&mut cpu, LOW), iterations);
        let ptr = black_box(&mut native as *mut u64);
        unsafe { ptr.write_volatile(0); }
        let start = Instant::now();
        for _ in 0..black_box(iterations) {
            unsafe { ptr.write_volatile(ptr.read_volatile().wrapping_add(1)); }
        }
        let native_ns = start.elapsed().as_nanos();
        assert_eq!(black_box(native), iterations);
        println!("BENCH sample={sample} iterations={iterations} guest_ns={guest_ns} native_ns={native_ns}");
    }
    println!("DETAIL benchmark stats={:?}", cpu.cpu_stats().unwrap());
    let stats = cpu.cpu_stats().unwrap();
    if std::env::var("WIE_JIT_MEM").as_deref() == Ok("slow") {
        assert!(stats.load_calls >= iterations * 5 && stats.store_calls >= iterations * 5);
    } else {
        assert!(stats.load_calls + stats.store_calls < iterations,
            "cached memory path unexpectedly used per-access helpers");
    }
}

fn main() {
    assert!(cfg!(all(target_arch = "aarch64", target_os = "macos")), "native Apple Silicon only");
    let page_size = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
    assert_eq!(page_size, 16384, "this probe targets the measured 16KB host");
    println!("HOST arch={} page_size={page_size} memory_mode={}", std::env::consts::ARCH,
        std::env::var("WIE_JIT_MEM").unwrap_or_else(|_| "sticky".into()));
    let cases: &[(&str, fn())] = &[
        ("low_address", low_address), ("protection_change", protection_change),
        ("scalar_cross_page", scalar_cross_page), ("vector_cross_page", vector_cross_page),
        ("scalar_cross_page_store", scalar_cross_page_store),
        ("vector_cross_page_store", vector_cross_page_store),
        ("native_buffer_roundtrip", native_buffer_roundtrip), ("atomic_threads", atomic_threads),
        ("atomic_widths_and_faults", atomic_widths_and_faults),
        ("benchmark", benchmark),
    ];
    let selected = std::env::args().nth(1);
    assert!(selected.as_deref().is_none_or(|choice| cases.iter().any(|(name, _)| *name == choice)));
    for (name, test) in cases {
        if selected.as_deref().is_some_and(|selected| selected != *name) { continue; }
        test(); // release uses panic=abort; runner isolates each case in a child
        println!("CASE {name} PASS");
    }
    println!("BOUNDARY cpu_memory_only=true wine=false fex=false steam=false cs2=false");
}
