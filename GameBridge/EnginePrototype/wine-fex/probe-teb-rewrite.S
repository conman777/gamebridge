#if defined(__aarch64__)
.text
.p2align 2
.globl _probe_veneer_mov_start
.globl _probe_veneer_mov_end
.globl _probe_veneer_mov_helper_literal
.globl _probe_veneer_mov_return_branch
_probe_veneer_mov_start:
    sub sp, sp, #0x310
    stp x0, x1, [sp, #0]
    stp x2, x3, [sp, #16]
    stp x4, x5, [sp, #32]
    stp x6, x7, [sp, #48]
    stp x8, x9, [sp, #64]
    stp x10, x11, [sp, #80]
    stp x12, x13, [sp, #96]
    stp x14, x15, [sp, #112]
    stp x16, x17, [sp, #128]
    stp x18, x19, [sp, #144]
    stp x20, x21, [sp, #160]
    stp x22, x23, [sp, #176]
    stp x24, x25, [sp, #192]
    stp x26, x27, [sp, #208]
    stp x28, x29, [sp, #224]
    str x30, [sp, #240]
    mrs x16, nzcv
    str x16, [sp, #248]
    stp q0, q1, [sp, #256]
    stp q2, q3, [sp, #288]
    stp q4, q5, [sp, #320]
    stp q6, q7, [sp, #352]
    stp q8, q9, [sp, #384]
    stp q10, q11, [sp, #416]
    stp q12, q13, [sp, #448]
    stp q14, q15, [sp, #480]
    stp q16, q17, [sp, #512]
    stp q18, q19, [sp, #544]
    stp q20, q21, [sp, #576]
    stp q22, q23, [sp, #608]
    stp q24, q25, [sp, #640]
    stp q26, q27, [sp, #672]
    stp q28, q29, [sp, #704]
    stp q30, q31, [sp, #736]
    mrs x16, fpcr
    str x16, [sp, #768]
    mrs x16, fpsr
    str x16, [sp, #776]
    ldr x16, _probe_veneer_mov_helper_literal
    blr x16
    /* The C rewriter patches this STR's scaled imm12 to Rd * 8. */
    str x0, [sp, #0]
    nop
    ldp q0, q1, [sp, #256]
    ldp q2, q3, [sp, #288]
    ldp q4, q5, [sp, #320]
    ldp q6, q7, [sp, #352]
    ldp q8, q9, [sp, #384]
    ldp q10, q11, [sp, #416]
    ldp q12, q13, [sp, #448]
    ldp q14, q15, [sp, #480]
    ldp q16, q17, [sp, #512]
    ldp q18, q19, [sp, #544]
    ldp q20, q21, [sp, #576]
    ldp q22, q23, [sp, #608]
    ldp q24, q25, [sp, #640]
    ldp q26, q27, [sp, #672]
    ldp q28, q29, [sp, #704]
    ldp q30, q31, [sp, #736]
    ldr x16, [sp, #768]
    msr fpcr, x16
    ldr x16, [sp, #776]
    msr fpsr, x16
    ldr x16, [sp, #248]
    msr nzcv, x16
    ldp x0, x1, [sp, #0]
    ldp x2, x3, [sp, #16]
    ldp x4, x5, [sp, #32]
    ldp x6, x7, [sp, #48]
    ldp x8, x9, [sp, #64]
    ldp x10, x11, [sp, #80]
    ldp x12, x13, [sp, #96]
    ldp x14, x15, [sp, #112]
    ldp x16, x17, [sp, #128]
    ldp x18, x19, [sp, #144]
    ldp x20, x21, [sp, #160]
    ldp x22, x23, [sp, #176]
    ldp x24, x25, [sp, #192]
    ldp x26, x27, [sp, #208]
    ldp x28, x29, [sp, #224]
    ldr x30, [sp, #240]
    add sp, sp, #0x310
_probe_veneer_mov_return_branch:
    b .
    .p2align 3
_probe_veneer_mov_helper_literal:
    .quad 0
_probe_veneer_mov_end:

.globl _probe_check_representative_state
_probe_check_representative_state:
    /* Preserve every host-ABI callee-saved value touched by this harness. */
    sub sp, sp, #208
    stp x19, x20, [sp, #0]
    stp x28, x29, [sp, #16]
    str x30, [sp, #32]
    str x21, [sp, #40]
    stp q8, q9, [sp, #48]
    stp q10, q11, [sp, #80]
    stp q12, q13, [sp, #112]
    stp q14, q15, [sp, #144]
    mrs x9, nzcv
    str x9, [sp, #176]
    mrs x9, fpcr
    str x9, [sp, #184]
    mrs x9, fpsr
    str x9, [sp, #192]
    mov x29, sp
    mov x19, x0                  /* function pointer; also a preservation sample */
    mov x20, #0x2020
    mov x28, #0x2828
    mov x3, #0x303
    mov x17, #0x1717
    movi v0.16b, #0x10
    movi v7.16b, #0x27
    movi v15.16b, #0x3f
    movi v31.16b, #0x5f
    mov x9, #0xa0000000
    msr nzcv, x9
    msr fpcr, xzr               /* safe controlled IEEE default */
    msr fpsr, xzr
    mov x21, sp                 /* x21 is preserved by the tested veneer */
    blr x19

    /* Capture status before CMP or any other checker instruction changes it. */
    mrs x11, nzcv
    mrs x12, fpcr
    mrs x13, fpsr
    mov x0, #0                  /* fail unless every representative check passes */
    cmp sp, x21
    b.ne 9f
    mov x10, #0x2020
    cmp x20, x10
    b.ne 9f
    mov x10, #0x2828
    cmp x28, x10
    b.ne 9f
    cmp x3, #0x303
    b.ne 9f
    mov x10, #0x1717
    cmp x17, x10
    b.ne 9f
    mov x10, #0xa0000000
    cmp x11, x10
    b.ne 9f
    cbnz x12, 9f
    cbnz x13, 9f
    movi v1.16b, #0x10
    eor v1.16b, v1.16b, v0.16b
    umaxv b1, v1.16b
    fmov w9, s1
    cbnz w9, 9f
    movi v1.16b, #0x27
    eor v1.16b, v1.16b, v7.16b
    umaxv b1, v1.16b
    fmov w9, s1
    cbnz w9, 9f
    movi v1.16b, #0x3f
    eor v1.16b, v1.16b, v15.16b
    umaxv b1, v1.16b
    fmov w9, s1
    cbnz w9, 9f
    movi v1.16b, #0x5f
    eor v1.16b, v1.16b, v31.16b
    umaxv b1, v1.16b
    fmov w9, s1
    cbnz w9, 9f
    mov x0, #1
9:
    /* Restore original control/status before any return to C. */
    ldr x9, [sp, #176]
    msr nzcv, x9
    ldr x9, [sp, #184]
    msr fpcr, x9
    ldr x9, [sp, #192]
    msr fpsr, x9
    ldp q8, q9, [sp, #48]
    ldp q10, q11, [sp, #80]
    ldp q12, q13, [sp, #112]
    ldp q14, q15, [sp, #144]
    ldr x30, [sp, #32]
    ldr x21, [sp, #40]
    ldp x28, x29, [sp, #16]
    ldp x19, x20, [sp, #0]
    add sp, sp, #208
    ret
#endif
