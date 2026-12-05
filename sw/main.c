// Bare-metal test program: Fibonacci numbers and CRC-32, printed on the
// console port. RV32I has no multiply or divide, so decimal printing uses a
// shift-and-subtract divider instead of libgcc.

#define CONSOLE (*(volatile unsigned int *)0x10000000u)

static void put_char(char c) { CONSOLE = (unsigned char)c; }

static void put_str(const char *s)
{
    while (*s)
        put_char(*s++);
}

static void put_hex(unsigned int v)
{
    for (int shift = 28; shift >= 0; shift -= 4)
        put_char("0123456789abcdef"[(v >> shift) & 15u]);
}

static unsigned int div10(unsigned int n, unsigned int *rem)
{
    unsigned int q = 0, r = 0;
    for (int i = 31; i >= 0; i--) {
        r = (r << 1) | ((n >> i) & 1u);
        if (r >= 10u) {
            r -= 10u;
            q |= 1u << i;
        }
    }
    *rem = r;
    return q;
}

static void put_dec(unsigned int v)
{
    char buf[10];
    int n = 0;
    do {
        unsigned int digit;
        v = div10(v, &digit);
        buf[n++] = (char)('0' + digit);
    } while (v != 0u);
    while (n > 0)
        put_char(buf[--n]);
}

static unsigned int fib(unsigned int n)
{
    unsigned int a = 0, b = 1;
    while (n--) {
        unsigned int t = a + b;
        a = b;
        b = t;
    }
    return a;
}

static unsigned int crc32(const unsigned char *p, unsigned int len)
{
    unsigned int crc = 0xffffffffu;
    while (len--) {
        crc ^= *p++;
        for (int k = 0; k < 8; k++)
            crc = (crc >> 1) ^ (0xedb88320u & (0u - (crc & 1u)));
    }
    return ~crc;
}

int main(void)
{
    static const unsigned char check[] = "123456789";

    put_str("fib:");
    for (unsigned int i = 0; i < 16; i++) {
        put_char(' ');
        put_dec(fib(i));
    }
    put_str("\nfib(40)=");
    put_dec(fib(40));
    put_str("\ncrc32(\"123456789\")=");
    put_hex(crc32(check, sizeof check - 1));
    put_char('\n');
    return 0;
}
