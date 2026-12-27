#include <StdInc.h>

#ifdef ONESYNC_RUST
#include <random>

#include <catch_amalgamated.hpp>

#include <state/GameEvents_Five.h>

extern bool g_lengthHack;

namespace
{
// Both compilers round differently in the last digit (/fp:fast), anything beyond that is a bug.
bool Same(float left, float right)
{
	return std::abs(left - right) <= std::max({ 1.0f, std::abs(left), std::abs(right) }) * 1e-5f;
}

template<typename T>
std::enable_if_t<std::is_integral_v<T>, bool> Same(T left, T right)
{
	return left == right;
}

#define SAME(field) CHECK(Same(left.field, right.field))

void Compare(const CFireEvent& leftEvent, const CFireEvent& rightEvent)
{
	REQUIRE(leftEvent.fires.size() == rightEvent.fires.size());

	for (size_t i = 0; i < leftEvent.fires.size(); i++)
	{
		const auto& left = leftEvent.fires[i];
		const auto& right = rightEvent.fires[i];

		SAME(v1); SAME(isEntity); SAME(v2); SAME(entityGlobalId); SAME(v3); SAME(v4);
		SAME(v5X); SAME(v5Y); SAME(v5Z); SAME(posX); SAME(posY); SAME(posZ);
		SAME(v7); SAME(v8); SAME(maxChildren); SAME(v10); SAME(v11); SAME(v12);
		SAME(weaponHash); SAME(v13); SAME(fireId);
	}
}

void Compare(const CExplosionEvent& left, const CExplosionEvent& right)
{
	SAME(f186); SAME(f208); SAME(ownerNetId); SAME(f214); SAME(explosionType); SAME(damageScale);
	SAME(posX); SAME(posY); SAME(posZ); SAME(f242); SAME(f104); SAME(cameraShake);
	SAME(isAudible); SAME(f189); SAME(isInvisible); SAME(f126); SAME(f241); SAME(f243); SAME(f210);
	SAME(unkX); SAME(unkY); SAME(unkZ); SAME(f190); SAME(f191); SAME(f164);
	SAME(posX224); SAME(posY224); SAME(posZ224); SAME(f240); SAME(f218); SAME(f216);
}

template<typename TEvent>
void CompareParsers(const std::vector<uint8_t>& data, uint32_t flags)
{
	net::Span<uint8_t> span{ const_cast<uint8_t*>(data.data()), data.size() };
	rl::MessageBufferView cppBuffer{ span };
	rl::MessageBufferView rustBuffer{ span };

	auto cpp = std::make_shared<TEvent>();
	auto rust = std::make_shared<TEvent>();
	cpp->ParseCpp(cppBuffer, flags);
	rust->ParseRust(rustBuffer, flags);

	INFO("flags " << flags << ", " << data.size() << " bytes");
	Compare(*cpp, *rust);
}
}

TEST_CASE("Rust and C++ parse game events alike", "[onesync-rust]")
{
	const bool lengthHack = g_lengthHack;
	std::mt19937 random{ 20261227 };

	// a full event takes at most 5 * 37 bytes, shorter ones end in the middle of a field
	for (int i = 0; i < 40000; i++)
	{
		std::vector<uint8_t> data(random() % 200);
		// mostly zeroes or ones reach the branches that random bits rarely take
		const auto bias = random() % 3;
		for (auto& byte : data)
		{
			byte = uint8_t((bias == 1) ? (random() & random() & random()) : (bias == 2) ? (random() | random() | random()) : random());
		}

		const uint32_t flags = random() % 8;
		g_lengthHack = flags & OneSyncParseFlags::LengthHack;

		CompareParsers<CFireEvent>(data, flags);
		CompareParsers<CExplosionEvent>(data, flags);
	}

	g_lengthHack = lengthHack;
}
#endif
