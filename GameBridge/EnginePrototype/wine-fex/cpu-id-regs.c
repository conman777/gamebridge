/* Synthesize AArch64 ID register values on macOS, where EL0 cannot read them.
 *
 * Windows ARM64 software (and FEX) reads these from
 * HKLM\Hardware\Description\System\CentralProcessor\N as "CP <sysreg id>" QWORDs.
 * Wine fills them from SMBIOS on Linux; its macOS implementation is a stub.
 * Values are built only from hw.optional.arm.FEAT_* and cache sysctls, so a
 * feature is reported only when macOS says the CPU has it.  macOS traps EL0
 * reads of CTR_EL0 too, so it is rebuilt from hw.cachelinesize.
 *
 * Prints one "<reg id hex> <value hex>" line per register. */
#include <stdint.h>
#include <stdio.h>
#include <sys/sysctl.h>

static int feat( const char *name )
{
    char key[96];
    int value = 0;
    size_t size = sizeof(value);
    snprintf( key, sizeof(key), "hw.optional.arm.%s", name );
    if (sysctlbyname( key, &value, &size, NULL, 0 )) return 0;
    return value != 0;
}

#define FIELD(value, shift) ((uint64_t)(value) << (shift))

int main( void )
{
    uint64_t isar0 = 0, isar1 = 0, isar2 = 0, pfr0 = 0, pfr1 = 0, mmfr0 = 0, mmfr1 = 0, mmfr2 = 0, ctr;
    uint64_t line_size = 0;
    size_t size = sizeof(line_size);
    unsigned int line_log2 = 0;

    if (sysctlbyname( "hw.cachelinesize", &line_size, &size, NULL, 0 ) || line_size < 16) return 1;
    while ((4ull << line_log2) < line_size) line_log2++;  /* log2 of the line size in 4-byte words */
    /* RES1 bit 31, PIPT instruction cache, equal I/D line, ERG and CWG sizes.
     * IDC/DIC stay clear so callers perform explicit cache maintenance. */
    ctr = FIELD( 1, 31 ) | FIELD( line_log2, 24 ) | FIELD( line_log2, 20 ) | FIELD( line_log2, 16 ) |
          FIELD( 3, 14 ) | FIELD( line_log2, 0 );

    isar0 |= FIELD( feat( "FEAT_PMULL" ) ? 2 : feat( "FEAT_AES" ), 4 );
    isar0 |= FIELD( feat( "FEAT_SHA1" ), 8 );
    isar0 |= FIELD( feat( "FEAT_SHA512" ) ? 2 : feat( "FEAT_SHA256" ), 12 );
    isar0 |= FIELD( feat( "FEAT_CRC32" ), 16 );
    isar0 |= FIELD( feat( "FEAT_LSE128" ) ? 3 : feat( "FEAT_LSE" ) ? 2 : 0, 20 );
    isar0 |= FIELD( feat( "FEAT_RDM" ), 28 );
    isar0 |= FIELD( feat( "FEAT_SHA3" ), 32 );
    isar0 |= FIELD( feat( "FEAT_DotProd" ), 44 );
    isar0 |= FIELD( feat( "FEAT_FHM" ), 48 );
    isar0 |= FIELD( feat( "FEAT_FlagM2" ) ? 2 : feat( "FEAT_FlagM" ), 52 );
    isar0 |= FIELD( feat( "FEAT_RNG" ), 60 );

    isar1 |= FIELD( feat( "FEAT_DPB2" ) ? 2 : feat( "FEAT_DPB" ), 0 );
    isar1 |= FIELD( feat( "FEAT_JSCVT" ), 12 );
    isar1 |= FIELD( feat( "FEAT_FCMA" ), 16 );
    isar1 |= FIELD( feat( "FEAT_LRCPC3" ) ? 3 : feat( "FEAT_LRCPC2" ) ? 2 : feat( "FEAT_LRCPC" ), 20 );
    isar1 |= FIELD( feat( "FEAT_FRINTTS" ), 32 );
    isar1 |= FIELD( feat( "FEAT_SB" ), 36 );
    isar1 |= FIELD( feat( "FEAT_SPECRES2" ) ? 2 : feat( "FEAT_SPECRES" ), 40 );
    isar1 |= FIELD( feat( "FEAT_EBF16" ) ? 2 : feat( "FEAT_BF16" ), 44 );
    isar1 |= FIELD( feat( "FEAT_I8MM" ), 52 );

    isar2 |= FIELD( feat( "FEAT_WFxT" ) ? 2 : 0, 0 );
    isar2 |= FIELD( feat( "FEAT_RPRES" ), 4 );
    isar2 |= FIELD( feat( "FEAT_MOPS" ), 16 );
    isar2 |= FIELD( feat( "FEAT_HBC" ), 20 );
    isar2 |= FIELD( feat( "FEAT_CSSC" ), 52 );

    /* EL0/EL1: AArch64 only.  FP/AdvSIMD: 0 = present, 1 = with half precision. */
    pfr0 |= FIELD( 1, 0 ) | FIELD( 1, 4 );
    pfr0 |= FIELD( feat( "FEAT_FP16" ), 16 ) | FIELD( feat( "FEAT_FP16" ), 20 );
    pfr0 |= FIELD( feat( "FEAT_DIT" ), 48 );
    pfr0 |= FIELD( feat( "FEAT_CSV2" ), 56 ) | FIELD( feat( "FEAT_CSV3" ), 60 );

    pfr1 |= FIELD( feat( "FEAT_BTI" ), 0 );
    pfr1 |= FIELD( feat( "FEAT_SSBS" ) ? 2 : 0, 4 );
    /* SME is left clear: Windows/Wine thread contexts do not preserve SME state. */

    mmfr0 |= FIELD( feat( "FEAT_ECV" ), 60 );
    mmfr1 |= FIELD( feat( "FEAT_AFP" ), 44 );
    mmfr2 |= FIELD( feat( "FEAT_LSE2" ), 32 );

    /* MIDR_EL1 is not readable at EL0 on macOS; report Apple as implementer, part unknown. */
    printf( "4000 %llx\n", 0x610f0000ull );
    printf( "4020 %llx\n4021 %llx\n", pfr0, pfr1 );
    printf( "4030 %llx\n4031 %llx\n4032 %llx\n", isar0, isar1, isar2 );
    printf( "4038 %llx\n4039 %llx\n403a %llx\n", mmfr0, mmfr1, mmfr2 );
    printf( "5801 %llx\n", ctr );
    return 0;
}
